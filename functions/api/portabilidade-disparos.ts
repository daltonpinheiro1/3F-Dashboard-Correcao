import {
  authorizeRequest,
  clientIp,
  json,
  requirePortabilidadeRead,
  type EnvAuth,
} from '../_lib/auth';
import { allowRateDistributed, type RateLimitEnv } from '../_lib/rateLimit';
import {
  JANELA_LIVE_DIAS,
  diasBrtEntre,
  inicioDiaBrtMenos,
  lerSnapshotsDias,
  type SomaSnapshots,
} from '../_lib/disparosSnapshot';
import { fetchMatrixHint } from './portabilidade-matrix';

const ACOES = ['consult', 'cancel', 'open', 'activate', 'reschedule'] as const;

type Env = EnvAuth & RateLimitEnv & {
  PORTABILIDADE_SUPABASE_URL?: string;
  PORTABILIDADE_SUPABASE_SERVICE_KEY?: string;
};

type AcaoRow = {
  concluidas_hoje: number;
  falha_hoje: number;
  bko_hoje: number;
  enfileiradas_hoje: number;
  pendentes_vencidos: number;
  pendentes_agendados: number;
  pendentes_janela_08h_hoje: number;
  pendentes_janela_08h_amanha: number;
};

function emptyAcao(): AcaoRow {
  return {
    concluidas_hoje: 0,
    falha_hoje: 0,
    bko_hoje: 0,
    enfileiradas_hoje: 0,
    pendentes_vencidos: 0,
    pendentes_agendados: 0,
    pendentes_janela_08h_hoje: 0,
    pendentes_janela_08h_amanha: 0,
  };
}

function portabConfig(env: Env) {
  const url = (env.PORTABILIDADE_SUPABASE_URL || '').replace(/\/$/, '');
  const key = (env.PORTABILIDADE_SUPABASE_SERVICE_KEY || '').trim();
  if (!url || !key) return null;
  return { url, key };
}

/** Epoch ms — aceita Z ou +00:00. */
function toEpoch(iso: string | undefined | null): number | null {
  if (!iso) return null;
  const t = Date.parse(iso);
  return Number.isFinite(t) ? t : null;
}

/** Início do dia operacional BRT (UTC-3) como ISO UTC. */
function inicioDiaBrt(agora = new Date()): string {
  const spMs = agora.getTime() - 3 * 3600_000;
  const sp = new Date(spMs);
  const y = sp.getUTCFullYear();
  const m = sp.getUTCMonth();
  const d = sp.getUTCDate();
  return new Date(Date.UTC(y, m, d, 3, 0, 0)).toISOString(); // 00:00 BRT = 03:00 UTC
}

function mesBoundsBrt(ym: string): { start: string; end: string; label: string } | null {
  const m = /^(\d{4})-(\d{2})$/.exec(ym.trim());
  if (!m) return null;
  const y = Number(m[1]);
  const mo = Number(m[2]);
  if (!Number.isFinite(y) || mo < 1 || mo > 12) return null;
  return {
    start: new Date(Date.UTC(y, mo - 1, 1, 3, 0, 0)).toISOString(),
    end: new Date(Date.UTC(y, mo, 1, 3, 0, 0)).toISOString(),
    label: `${y}-${String(mo).padStart(2, '0')}`,
  };
}

function janela08hBrt(agora: Date) {
  const spMs = agora.getTime() - 3 * 3600_000;
  const sp = new Date(spMs);
  const y = sp.getUTCFullYear();
  const m = sp.getUTCMonth();
  const d = sp.getUTCDate();
  const hoje08Utc = Date.UTC(y, m, d, 11, 0, 0);
  const hoje09Utc = hoje08Utc + 3600_000;
  const amanha08Utc = hoje08Utc + 86400_000;
  const amanha09Utc = amanha08Utc + 3600_000;
  return {
    h08: hoje08Utc,
    h09: hoje09Utc,
    a08: amanha08Utc,
    a09: amanha09Utc,
  };
}

async function sbCount(
  cfg: { url: string; key: string },
  params: Record<string, string>,
  table = 'fila_acoes_portabilidade',
): Promise<number> {
  const q = new URLSearchParams({ ...params, select: 'id', limit: '1' });
  const r = await fetch(`${cfg.url}/rest/v1/${table}?${q}`, {
    headers: {
      apikey: cfg.key,
      Authorization: `Bearer ${cfg.key}`,
      Prefer: 'count=exact',
    },
  });
  if (!r.ok) {
    throw new Error(`Supabase count HTTP ${r.status}: ${(await r.text()).slice(0, 120)}`);
  }
  const cr = r.headers.get('content-range') || '';
  const total = cr.includes('/') ? cr.split('/').pop() : '';
  if (!total || total === '*') return 0;
  return Number(total) || 0;
}

export type PendenteRow = { id?: number; acao?: string; executar_apos?: string; created_at?: string };

export type PendentesLidos = { rows: PendenteRow[]; truncado: boolean; erro: boolean };

/** Cloudflare Free = 50 subrequests/invocação; o resto do painel usa ~40 no escopo mês. */
export const MAX_PAGINAS_PENDENTES_DIA = 10;
export const MAX_PAGINAS_PENDENTES_MES = 4;
const PAGINA_PENDENTES = 1000;

/**
 * Keyset por id (id=gt.<último>&order=id.asc): offset pula/duplica linhas quando a
 * fila muda durante a leitura. Página que falha ou teto atingido → truncado.
 */
export async function lerPendentesKeyset(
  buscar: (params: Record<string, string>) => Promise<PendenteRow[] | null>,
  maxPaginas: number,
): Promise<PendentesLidos> {
  const rows: PendenteRow[] = [];
  let ultimo: number | null = null;
  for (let pagina = 0; pagina < maxPaginas; pagina++) {
    const params: Record<string, string> = {
      status: 'eq.pendente',
      select: 'id,acao,executar_apos,created_at',
      order: 'id.asc',
      limit: String(PAGINA_PENDENTES),
    };
    if (ultimo != null) params.id = `gt.${ultimo}`;
    const batch = await buscar(params);
    if (!batch) return { rows, truncado: true, erro: true };
    rows.push(...batch);
    if (batch.length < PAGINA_PENDENTES) return { rows, truncado: false, erro: false };
    const id = Number(batch[batch.length - 1]?.id);
    if (!Number.isFinite(id)) return { rows, truncado: true, erro: true };
    ultimo = id;
  }
  return { rows, truncado: true, erro: false };
}

const TICKETS_ABERTOS = '("Portabilidade Pendente","Conflito","Portabilidade Suspensa","Cancelamento Pendente")';
const FRESCOR_HORAS = 48;

/** Tickets abertos (em ciclo) sem retorno de consulta há > 48h — alarme de reconsulta travada. */
async function frescorTickets(cfg: { url: string; key: string }, agora: Date) {
  const limite = new Date(agora.getTime() - FRESCOR_HORAS * 3600_000).toISOString();
  const base = {
    order_number: 'like.1-*',
    status: 'not.in.(excedeu_tentativas,nova_linha)',
    ticket_status: `in.${TICKETS_ABERTOS}`,
  };
  try {
    const [abertos, parados] = await Promise.all([
      sbCount(cfg, base, 'consultas_enviadas_pos_aceite'),
      sbCount(
        cfg,
        { ...base, or: `(ultimo_retorno_em.is.null,ultimo_retorno_em.lt.${limite})` },
        'consultas_enviadas_pos_aceite',
      ),
    ]);
    return {
      horas: FRESCOR_HORAS,
      abertos,
      sem_consulta: parados,
      pct_sem_consulta: abertos ? Math.round((parados / abertos) * 1000) / 10 : 0,
    };
  } catch {
    return null;
  }
}

/** Schema alinhado ao bot (`app/core/dia_brt.py`). */
const SCHEMA_METRICAS_VERSION = '2026.11.28';

/** Aceite do POST (fila isValid) vs bilhete/webhook (CE) — mesma semântica do bot. */
async function cicloEnvioRetorno(
  cfg: { url: string; key: string },
  hoje: string,
  agora: Date,
) {
  const h4 = new Date(agora.getTime() - 4 * 3600_000).toISOString();
  const h24 = new Date(agora.getTime() - 24 * 3600_000).toISOString();
  const ceBase = {
    order_number: 'like.1-*',
    status: 'in.(enviada,aguardando_os)',
    order_status: 'not.in.(Concluído,Cancelado)',
  };
  try {
    const aceitosEntries = await Promise.all(
      ACOES.map(async (acao) => {
        const n = await sbCount(cfg, {
          acao: `eq.${acao}`,
          status: 'eq.concluida',
          resultado_is_valid: 'eq.true',
          executed_at: `gte.${hoje}`,
        });
        return [acao, n] as const;
      }),
    );
    const aceitos_hoje = Object.fromEntries(aceitosEntries) as Record<string, number>;
    const [
      retornos_hoje,
      retornos_tabela_hoje,
      backlog_enviada,
      aguardando_webhook_24h,
      sla_atrasado_4h,
      ce_marcado_envio_hoje,
    ] = await Promise.all([
      sbCount(
        cfg,
        { order_number: 'like.1-*', ultimo_retorno_em: `gte.${hoje}` },
        'consultas_enviadas_pos_aceite',
      ),
      sbCount(cfg, { created_at: `gte.${hoje}` }, 'retornos_reprocessamento').catch(() => 0),
      sbCount(cfg, ceBase, 'consultas_enviadas_pos_aceite'),
      sbCount(cfg, { ...ceBase, enviada_em: `gte.${h24}` }, 'consultas_enviadas_pos_aceite'),
      sbCount(
        cfg,
        { ...ceBase, enviada_em: `gte.${h24}`, and: `(enviada_em.lt.${h4})` },
        'consultas_enviadas_pos_aceite',
      ),
      sbCount(
        cfg,
        { order_number: 'like.1-*', ultimo_envio_em: `gte.${hoje}` },
        'consultas_enviadas_pos_aceite',
      ).catch(() => 0),
    ]);
    return {
      nota:
        'aceite=isValid na fila; bilhete=webhook/CE (retornos_hoje); retornos_tabela_hoje=linhas retornos_reprocessamento; âncora=início dia BRT',
      aceitos_hoje,
      aceitos_hoje_total: Object.values(aceitos_hoje).reduce((a, b) => a + b, 0),
      ce_marcado_envio_hoje,
      retornos_hoje,
      retornos_tabela_hoje,
      aguardando_retorno: backlog_enviada,
      backlog_enviada,
      aguardando_webhook_24h,
      sla_atrasado_4h,
    };
  } catch {
    return null;
  }
}

/** Estoque CE consultável (OS 1-*, sem nova_linha) — espelho bot `_curadoria_ce`. */
async function curadoriaCe(cfg: { url: string; key: string }, hoje: string) {
  const base = {
    order_number: 'like.1-*',
    status: 'not.in.(nova_linha)',
  };
  try {
    const [sem_order, sem_ticket, cancelada_sem_motivos, cura_motivos_hoje] = await Promise.all([
      sbCount(cfg, { ...base, or: '(order_status.is.null,order_status.eq.)' }, 'consultas_enviadas_pos_aceite'),
      sbCount(cfg, { ...base, or: '(ticket_status.is.null,ticket_status.eq.)' }, 'consultas_enviadas_pos_aceite'),
      sbCount(
        cfg,
        {
          ...base,
          ticket_status: 'eq.Portabilidade Cancelada',
          and: '(or(motivo_recusa.is.null,motivo_recusa.eq.),or(motivo_cancelamento.is.null,motivo_cancelamento.eq.))',
        },
        'consultas_enviadas_pos_aceite',
      ),
      sbCount(
        cfg,
        {
          ultimo_retorno_em: `gte.${hoje}`,
          or: '(and(motivo_recusa.not.is.null,motivo_recusa.neq.),and(motivo_cancelamento.not.is.null,motivo_cancelamento.neq.))',
        },
        'consultas_enviadas_pos_aceite',
      ),
    ]);
    return { sem_order, sem_ticket, cancelada_sem_motivos, cura_motivos_hoje };
  } catch {
    return null;
  }
}

/** Motivos de jornada SMS no CE consultável (OS 1-*). */
async function smsMotivosCe(cfg: { url: string; key: string }) {
  const base = { order_number: 'like.1-*', status: 'not.in.(nova_linha)' };
  try {
    const patterns: [string, string][] = [
      ['Sem Resposta do SMS do Cliente', '*Sem Resposta*SMS*'],
      ['Rejeição do Cliente via SMS', '*Rejei*via SMS*'],
    ];
    const por_motivo: Record<string, number> = {};
    let total = 0;
    for (const [label, pat] of patterns) {
      const n = await sbCount(
        cfg,
        {
          ...base,
          or: `(motivo_recusa.ilike.${pat},motivo_cancelamento.ilike.${pat})`,
        },
        'consultas_enviadas_pos_aceite',
      );
      por_motivo[label] = n;
      total += n;
    }
    return { total, por_motivo };
  } catch {
    return null;
  }
}

function fechamentoLocal(input: {
  ciclo: Awaited<ReturnType<typeof cicloEnvioRetorno>>;
  curadoria: Awaited<ReturnType<typeof curadoriaCe>>;
  consultConcluidas: number;
}): { ok: boolean; quebra: string[]; warn: string[]; deltas: Record<string, number | null> } {
  const quebra: string[] = [];
  const warn: string[] = [];
  const ciclo = input.ciclo;
  const curadoria = input.curadoria;
  const aceitos = ciclo?.aceitos_hoje_total ?? 0;
  const concl = input.consultConcluidas;
  if (aceitos > concl) {
    quebra.push(`E_aceitos_gt_concluidas aceitos=${aceitos} concl=${concl}`);
  }
  const retCe = ciclo?.retornos_hoje ?? 0;
  const retTab = ciclo?.retornos_tabela_hoje ?? 0;
  const ratio = retTab ? Math.round((retCe / retTab) * 1000) / 1000 : null;
  if (retTab && retCe && Math.abs(retCe - retTab) > Math.max(50, Math.floor(0.5 * retTab))) {
    warn.push(`W_retornos_ratio ce=${retCe} tabela=${retTab} ratio=${ratio}`);
  }
  return {
    ok: quebra.length === 0,
    quebra,
    warn,
    deltas: {
      consult_concluidas: concl,
      aceitos_hoje_total: aceitos,
      cancelada_sem_motivos: curadoria?.cancelada_sem_motivos ?? null,
      retornos_hoje: retCe,
      retornos_tabela_hoje: retTab,
      retornos_ratio: ratio,
    },
  };
}

async function buildPainel(cfg: { url: string; key: string }, env: EnvAuth, mesYm?: string) {
  const agora = new Date();
  const agoraMs = agora.getTime();
  const bounds = mesYm ? mesBoundsBrt(mesYm) : null;
  const periodoStart = bounds?.start || inicioDiaBrt(agora);
  const periodoEnd = bounds?.end || null; // null = aberto (só >= start = hoje)
  const hoje = inicioDiaBrt(agora);
  const { h08, h09, a08, a09 } = janela08hBrt(agora);
  const escopoMes = Boolean(bounds);

  // Fila guarda finalizadas só 7d: no mês, dias < hoje−N vêm do snapshot diário.
  const cutoffLive = inicioDiaBrtMenos(agora, JANELA_LIVE_DIAS);
  const liveStart = escopoMes && cutoffLive > periodoStart ? cutoffLive : periodoStart;
  const liveVazio = Boolean(periodoEnd && liveStart >= periodoEnd);
  const diasSnapshot =
    escopoMes && liveStart > periodoStart
      ? diasBrtEntre(periodoStart, periodoEnd && periodoEnd < liveStart ? periodoEnd : liveStart)
      : [];
  const frescorPromise = frescorTickets(cfg, agora);
  const cicloPromise = cicloEnvioRetorno(cfg, hoje, agora);
  const curadoriaPromise = curadoriaCe(cfg, hoje);
  const smsMotivosPromise = smsMotivosCe(cfg);
  const snapPromise: Promise<SomaSnapshots | null> = diasSnapshot.length
    ? lerSnapshotsDias(env, diasSnapshot)
    : Promise.resolve(null);

  const rangeFor = (col: string): Record<string, string> => {
    if (!periodoEnd) return { [col]: `gte.${liveStart}` };
    return { and: `(${col}.gte.${liveStart},${col}.lt.${periodoEnd})` };
  };
  const countLive = (params: Record<string, string>) =>
    liveVazio ? Promise.resolve(0) : sbCount(cfg, params);

  const por_acao: Record<string, AcaoRow> = {};
  for (const acao of ACOES) por_acao[acao] = emptyAcao();

  const dayJobs: Promise<void>[] = [];
  for (const acao of ACOES) {
    dayJobs.push(
      (async () => {
        const [concluidas, falha, bko, enfileiradas] = await Promise.all([
          countLive({
            acao: `eq.${acao}`,
            status: 'eq.concluida',
            ...rangeFor('executed_at'),
          }),
          countLive({
            acao: `eq.${acao}`,
            status: 'eq.falha',
            ...rangeFor('executed_at'),
          }),
          countLive({
            acao: `eq.${acao}`,
            status: 'eq.bko',
            ...rangeFor('executed_at'),
          }),
          countLive({
            acao: `eq.${acao}`,
            ...rangeFor('created_at'),
          }),
        ]);
        por_acao[acao].concluidas_hoje = concluidas;
        por_acao[acao].falha_hoje = falha;
        por_acao[acao].bko_hoje = bko;
        por_acao[acao].enfileiradas_hoje = enfileiradas;
      })(),
    );
  }
  await Promise.all(dayJobs);

  const snap = await snapPromise;
  if (snap) {
    for (const acao of ACOES) {
      const s = snap.por_acao[acao];
      if (!s) continue;
      por_acao[acao].concluidas_hoje += s.concluidas;
      por_acao[acao].falha_hoje += s.falha;
      por_acao[acao].bko_hoje += s.bko;
      por_acao[acao].enfileiradas_hoje += s.enfileiradas;
    }
  }

  const pendentes = await lerPendentesKeyset(
    async (params) => {
      try {
        const r = await fetch(
          `${cfg.url}/rest/v1/fila_acoes_portabilidade?${new URLSearchParams(params)}`,
          { headers: { apikey: cfg.key, Authorization: `Bearer ${cfg.key}` } },
        );
        if (!r.ok) return null;
        const body = await r.json();
        return Array.isArray(body) ? (body as PendenteRow[]) : null;
      } catch {
        return null;
      }
    },
    escopoMes ? MAX_PAGINAS_PENDENTES_MES : MAX_PAGINAS_PENDENTES_DIA,
  );
  const truncated = pendentes.truncado;
  for (const row of pendentes.rows) {
    const acao = row.acao || '';
    if (!por_acao[acao]) continue;
    const eaMs = toEpoch(row.executar_apos);
    if (eaMs == null || eaMs <= agoraMs) por_acao[acao].pendentes_vencidos += 1;
    else por_acao[acao].pendentes_agendados += 1;
    if (eaMs != null && eaMs >= h08 && eaMs < h09) por_acao[acao].pendentes_janela_08h_hoje += 1;
    else if (eaMs != null && eaMs >= a08 && eaMs < a09) por_acao[acao].pendentes_janela_08h_amanha += 1;
  }

  const h6 = new Date(agoraMs - 6 * 3600_000).toISOString();
  const h24 = new Date(agoraMs - 24 * 3600_000).toISOString();
  // Leitura completa dispensa 3–4 counts (total, idade 6h/24h, criadas no mês).
  const contarPendentesLocal = (filtro: (createdMs: number | null) => boolean) =>
    Promise.resolve(pendentes.rows.filter((r) => filtro(toEpoch(r.created_at))).length);
  const h6Ms = Date.parse(h6);
  const h24Ms = Date.parse(h24);

  let mxHint = { matrix_version: '', matrix_version_tag: '' };
  try {
    mxHint = await fetchMatrixHint(cfg);
  } catch {
    /* badge opcional — não derruba o painel */
  }

  const [okLive, nokLive, pendentesAoVivo, concluidasGlob, bkoGlob, falhaGlob, pend6h, pend24h] =
    await Promise.all([
      countLive({ resultado_is_valid: 'eq.true', ...rangeFor('executed_at') }),
      countLive({ resultado_is_valid: 'eq.false', ...rangeFor('executed_at') }),
      truncated ? sbCount(cfg, { status: 'eq.pendente' }) : Promise.resolve(pendentes.rows.length),
      sbCount(cfg, { status: 'eq.concluida' }),
      sbCount(cfg, { status: 'eq.bko' }),
      sbCount(cfg, { status: 'eq.falha' }),
      truncated
        ? sbCount(cfg, { status: 'eq.pendente', created_at: `gte.${h6}` })
        : contarPendentesLocal((c) => c != null && c >= h6Ms),
      truncated
        ? sbCount(cfg, { status: 'eq.pendente', created_at: `lt.${h24}` })
        : contarPendentesLocal((c) => c != null && c < h24Ms),
    ]);

  const okPeriodo = okLive + (snap?.exec_ok || 0);
  const nokPeriodo = nokLive + (snap?.exec_nok || 0);
  const somaSnap = (campo: 'concluidas' | 'falha' | 'bko' | 'enfileiradas') =>
    snap ? Object.values(snap.por_acao).reduce((a, r) => a + r[campo], 0) : 0;

  let totaisMes: Record<string, number> | null = null;
  if (escopoMes && periodoEnd) {
    const [pendMes, concMes, bkoMes, falhaMes, enfileiradasMes] = await Promise.all([
      truncated
        ? sbCount(cfg, {
            status: 'eq.pendente',
            and: `(created_at.gte.${periodoStart},created_at.lt.${periodoEnd})`,
          })
        : contarPendentesLocal(
            (c) => c != null && c >= Date.parse(periodoStart) && c < Date.parse(periodoEnd),
          ),
      countLive({ status: 'eq.concluida', ...rangeFor('executed_at') }),
      countLive({ status: 'eq.bko', ...rangeFor('executed_at') }),
      countLive({ status: 'eq.falha', ...rangeFor('executed_at') }),
      countLive({ ...rangeFor('created_at') }),
    ]);
    totaisMes = {
      pendentes: pendMes,
      concluidas: concMes + somaSnap('concluidas'),
      bko: bkoMes + somaSnap('bko'),
      falha: falhaMes + somaSnap('falha'),
      enfileiradas: enfileiradasMes + somaSnap('enfileiradas'),
      execucoes: okPeriodo + nokPeriodo,
    };
  }
  const cobertura = escopoMes
    ? {
        live_desde: liveVazio ? null : liveStart,
        dias_snapshot: snap?.dias_lidos.length || 0,
        dias_sem_snapshot: snap?.dias_sem_snapshot || [],
        completa: !snap || snap.dias_sem_snapshot.length === 0,
      }
    : null;

  const totalExec = okPeriodo + nokPeriodo;
  const taxa = totalExec > 0 ? Math.round((okPeriodo / totalExec) * 1000) / 10 : 0;

  const [frescor_tickets, ciclo_envio_retorno, curadoria_ce, sms_motivos_ce] = await Promise.all([
    frescorPromise,
    cicloPromise,
    curadoriaPromise,
    smsMotivosPromise,
  ]);
  const consultConcluidas = por_acao.consult?.concluidas_hoje ?? 0;
  const fechamento = fechamentoLocal({
    ciclo: ciclo_envio_retorno,
    curadoria: curadoria_ce,
    consultConcluidas,
  });

  return {
    ok: true,
    fonte: 'supabase:fila_acoes_portabilidade',
    timestamp: agora.toISOString(),
    dia_brt: hoje.slice(0, 10),
    dia_operacional_brt: hoje,
    anchors: { inicio_dia_brt_iso: hoje },
    schema_metricas_version: SCHEMA_METRICAS_VERSION,
    periodo: {
      mes: bounds?.label || null,
      inicio: periodoStart,
      fim: periodoEnd,
      escopo: escopoMes ? 'mes' : 'dia',
      label: escopoMes ? `Mês ${bounds!.label}` : 'Dia BRT (hoje)',
    },
    matrix_version: mxHint.matrix_version,
    matrix_version_tag: mxHint.matrix_version_tag,
    taxa_sucesso_hoje: `${taxa}%`,
    taxa_sucesso_fila: `${taxa}%`,
    execucoes_hoje: totalExec,
    pendentes_amostra_truncada: truncated,
    pendentes_leitura: {
      lidas: pendentes.rows.length,
      truncada: truncated,
      falha_pagina: pendentes.erro,
      teto_paginas: escopoMes ? MAX_PAGINAS_PENDENTES_MES : MAX_PAGINAS_PENDENTES_DIA,
    },
    totais_ao_vivo: {
      pendentes: pendentesAoVivo,
      concluidas: concluidasGlob,
      bko: bkoGlob,
      falha: falhaGlob,
    },
    totais_mes: totaisMes,
    cobertura_mes: cobertura,
    frescor_tickets,
    ciclo_envio_retorno,
    curadoria_ce,
    sms_motivos_ce,
    fechamento,
    universos: {
      consultavel: 'OS 1-* e status≠nova_linha — único escopo de reconsulta/curadoria',
      fora_consultavel: 'Base TIM (OS fim sem bilhete), pré-OS e nova_linha — não exibir como ciclo consultável',
    },
    /** @deprecated use totais_ao_vivo */
    totais: {
      pendentes: pendentesAoVivo,
      concluidas: concluidasGlob,
      bko: bkoGlob,
      falha: falhaGlob,
    },
    pendentes_por_idade: {
      ultimas_6h: pend6h,
      mais_24h: pend24h,
    },
    disparos_dia: {
      nota: escopoMes
        ? `Execuções/enfileiramento no mês ${bounds!.label}: últimos ${JANELA_LIVE_DIAS} dias ao vivo na fila + dias anteriores do snapshot diário (a fila guarda finalizadas só 7 dias). Pendentes/janela 08h = ao vivo.`
        : 'Pendentes na janela 08h BRT são o lote de véspera — não confundir com ausência de disparo. Dia = BRT. Curadoria só OS 1-*.',
      agora_utc: agora.toISOString(),
      por_acao,
    },
  };
}

export async function onRequestGet(context: { request: Request; env: Env }) {
  const ip = clientIp(context.request);
  if (!(await allowRateDistributed(context.env, ip, 'portab-disparos', 60_000, 20))) {
    return json({ error: 'Rate limit. Aguarde 1 minuto.' }, 429);
  }

  const auth = requirePortabilidadeRead(await authorizeRequest(context.request, context.env));
  if (!auth.ok) {
    return json({ error: auth.error }, auth.status);
  }

  const cfg = portabConfig(context.env);
  if (!cfg) {
    return json(
      {
        error:
          'Secrets PORTABILIDADE_SUPABASE_URL / PORTABILIDADE_SUPABASE_SERVICE_KEY ausentes no Pages.',
      },
      503,
    );
  }

  const u = new URL(context.request.url);
  const mesParam = (u.searchParams.get('mes') || '').trim();
  const mes = mesParam && mesBoundsBrt(mesParam) ? mesBoundsBrt(mesParam)!.label : undefined;

  try {
    return json(await buildPainel(cfg, context.env, mes));
  } catch (exc) {
    const msg = exc instanceof Error ? exc.message : String(exc);
    return json({ error: `Falha ao montar disparos: ${msg}` }, 502);
  }
}
