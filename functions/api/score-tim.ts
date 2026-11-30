/**
 * Proxy fino Score_TIM — performance: enqueue rápido + status sob demanda.
 *
 * POST /api/score-tim          → POST {BASE}/queries  (202 + query_id)
 * GET  /api/score-tim?query_id= → GET  {BASE}/queries/{id} (+ fila se 202)
 * GET  /api/score-tim?stream=1&query_id= → SSE (poll interno do bot)
 * GET  /api/score-tim?queue=1 → GET {BASE}/queue (snapshot sem PII)
 * GET  /api/score-tim?lookup=1&cpf= → GET {BASE}/lookup?cpf=
 *
 * Secrets (Pages / .dev.vars): SCORE_TIM_BASE_URL, SCORE_TIM_API_KEY,
 * SCORE_TIM_ALLOWED_IPS (opcional; CSV de fallback).
 * Auth: sessão dashboard + aba consulta-tim (admin via ABAS_SO_ADMIN).
 * Rede: IPs públicos recentes vêm da VM (GET /office-egress → ip + ips[]).
 * Dual-WAN: a allowlist aceita o conjunto retido, nao so o ultimo.
 * SCORE_TIM_ALLOWED_IPS e reserva se a medicao falhar.
 */
import {
  authorizeRequest,
  clientIp,
  json,
  requireAba,
  sbFetch,
  type AuthResult,
  type EnvAuth,
} from '../_lib/auth';
import { allowRateDistributed, type RateLimitEnv } from '../_lib/rateLimit';
import {
  BR_UFS,
  clampPersonName,
  digitsOnly,
  isValidBrMobile,
  isValidCpf,
  normalizeBirthDate,
  ufFromPhone,
} from '../../shared/brIdentity';

type Env = EnvAuth &
  RateLimitEnv & {
    SCORE_TIM_BASE_URL?: string;
    SCORE_TIM_API_KEY?: string;
    /** CSV de IPs públicos do escritório. Vazio = sem trava de rede. */
    SCORE_TIM_ALLOWED_IPS?: string;
  };

const ABA = 'consulta-tim';
const UFS = new Set<string>(BR_UFS);
const MAX_NAME = 120;

/** Sessões que dispensam a trava de IP do escritório (demais usuários inalterados). */
const OFFICE_IP_BYPASS_EMAILS = new Set(['admin@3fcontact.com']);

function sessionEmail(auth: AuthResult): string {
  if (auth.ok && auth.mode === 'session' && auth.user?.email) {
    return String(auth.user.email).trim().toLowerCase();
  }
  return '';
}

function botConfig(env: Env): { base: string; key: string } | null {
  const base = (env.SCORE_TIM_BASE_URL || '').replace(/\/$/, '').trim();
  const key = (env.SCORE_TIM_API_KEY || '').trim();
  // Fail-closed: sem base ou sem key a consulta não sobe (evita bot aberto).
  if (!base || !key) return null;
  return { base, key };
}

function botHeaders(key: string): HeadersInit {
  return {
    Accept: 'application/json',
    'Content-Type': 'application/json',
    'X-API-Key': key,
  };
}

function maskCpf(cpf: string): string {
  const d = digitsOnly(cpf, 11).padStart(11, '0').slice(-11);
  return `***.***.${d.slice(6, 9)}-${d.slice(9)}`;
}

async function authorizeTim(req: Request, env: Env) {
  return requireAba(await authorizeRequest(req, env), ABA);
}

function allowedOfficeIps(env: Env): string[] {
  return String(env.SCORE_TIM_ALLOWED_IPS || '')
    .split(/[,\s]+/)
    .map((s) => s.trim())
    .filter(Boolean);
}

let officeEgressCache: { ips: string[]; at: number } | null = null;
const OFFICE_EGRESS_TTL_MS = 30_000;

function isPublicIpv4(raw: string): boolean {
  const parts = raw.split('.');
  if (parts.length !== 4) return false;
  const nums = parts.map((p) => Number(p));
  if (nums.some((n) => !Number.isInteger(n) || n < 0 || n > 255)) return false;
  const [a, b] = nums;
  if (a === 10 || a === 127 || a === 0) return false;
  if (a === 192 && b === 168) return false;
  if (a === 172 && b >= 16 && b <= 31) return false;
  return true;
}

function uniqPublicIps(values: unknown[]): string[] {
  const out: string[] = [];
  const seen = new Set<string>();
  for (const raw of values) {
    const ip = String(raw || '').trim();
    if (!ip || seen.has(ip) || !isPublicIpv4(ip)) continue;
    seen.add(ip);
    out.push(ip);
  }
  return out;
}

/** Só testes: o cache do IP da VM vive no isolate. */
export function resetOfficeEgressCacheForTests(): void {
  officeEgressCache = null;
}

/**
 * IPs medidos pela VM (ultimo + conjunto retido dual-WAN).
 * Falha ou resposta invalida: cai no cache / secret estatico.
 */
async function liveOfficeIps(env: Env): Promise<string[]> {
  const now = Date.now();
  if (officeEgressCache && now - officeEgressCache.at < OFFICE_EGRESS_TTL_MS) {
    return officeEgressCache.ips;
  }
  const cfg = botConfig(env);
  if (!cfg) return officeEgressCache?.ips ?? [];
  try {
    const r = await fetch(`${cfg.base}/office-egress`, {
      headers: botHeaders(cfg.key),
    });
    const data = (await r.json().catch(() => null)) as {
      ip?: string;
      ips?: unknown;
    } | null;
    const fromList = Array.isArray(data?.ips) ? data!.ips! : [];
    const merged = uniqPublicIps([...fromList, data?.ip]);
    if (r.ok && merged.length > 0) {
      officeEgressCache = { ips: merged, at: now };
      return merged;
    }
  } catch {
    /* medicao fora do ar: secret estatico ainda vale */
  }
  return officeEgressCache?.ips ?? [];
}

type AccessAuditEvent =
  | 'office_network_denied'
  | 'office_network_notice_ack'
  | 'office_network_allowed';

async function recordAccessAudit(
  env: Env,
  req: Request,
  auth: AuthResult,
  event: AccessAuditEvent,
  suspicious: boolean,
  extra: Record<string, unknown> = {},
): Promise<void> {
  try {
    const url = new URL(req.url);
    const actor =
      auth.ok && auth.mode === 'session' && auth.user
        ? {
            actor_email: auth.user.email || null,
            actor_user_id: auth.user.id || null,
            actor_mode: auth.mode,
          }
        : {
            actor_email: null,
            actor_user_id: null,
            actor_mode: auth.ok ? auth.mode : 'denied',
          };
    const row = {
      event,
      suspicious,
      client_ip: clientIp(req).slice(0, 64),
      user_agent: (req.headers.get('user-agent') || '').slice(0, 400),
      ...actor,
      http_method: req.method,
      request_path: `${url.pathname}${url.search}`.slice(0, 240),
      meta: {
        ...extra,
        referer: (req.headers.get('referer') || '').slice(0, 240),
        cf_country: req.headers.get('cf-ipcountry') || null,
      },
    };
    const r = await sbFetch(env, '/rest/v1/consulta_tim_access_audit', {
      method: 'POST',
      headers: { Prefer: 'return=minimal' },
      body: JSON.stringify(row),
    });
    if (!r.ok) {
      scoreTimLog('warn', 'access_audit_write_failed', {
        audit_event: event,
        status: r.status,
      });
      return;
    }
    if (suspicious) {
      try {
        await warnIfSuspiciousRepeat(env, row.client_ip, row.actor_email);
      } catch (err) {
        scoreTimLog('warn', 'consulta_tim_suspicious_repeat_failed', {
          error: err instanceof Error ? err.message.slice(0, 160) : 'count_fail',
        });
      }
    }
  } catch (err) {
    scoreTimLog('warn', 'access_audit_write_failed', {
      audit_event: event,
      error: err instanceof Error ? err.message.slice(0, 160) : 'audit_fail',
    });
  }
}

async function warnIfSuspiciousRepeat(
  env: Env,
  ip: string | null,
  email: string | null,
): Promise<void> {
  const parts: string[] = [];
  if (ip && ip !== 'unknown') parts.push(`client_ip.eq.${ip}`);
  if (email) parts.push(`actor_email.eq.${email}`);
  if (parts.length === 0) return;
  const since = new Date(Date.now() - 24 * 60 * 60 * 1000).toISOString();
  const q =
    `/rest/v1/consulta_tim_access_audit?select=id` +
    `&suspicious=eq.true&created_at=gte.${encodeURIComponent(since)}` +
    `&or=(${encodeURIComponent(parts.join(','))})`;
  const r = await sbFetch(env, q, {
    headers: { Prefer: 'count=exact', Range: '0-0' },
  });
  const total = Number((r.headers.get('content-range') || '').split('/')[1]);
  if (!Number.isFinite(total) || total < 3) return;
  scoreTimLog('warn', 'consulta_tim_suspicious_repeat', {
    ip: (ip || '').slice(0, 45),
    email: email || null,
    count_24h: total,
  });
}

/** Só esta aba. Sem IP medido e sem secret = sem trava (dev/CI). */
async function assertOfficeNetwork(
  req: Request,
  env: Env,
  auth: AuthResult,
): Promise<Response | null> {
  const email = sessionEmail(auth);
  if (email && OFFICE_IP_BYPASS_EMAILS.has(email)) {
    scoreTimLog('info', 'office_network_bypass_email', {
      email,
      ip: clientIp(req).slice(0, 45),
    });
    return null;
  }
  const live = await liveOfficeIps(env);
  // Conjunto medido pela VM substitui o secret. O secret so vale se a medicao
  // falhar — senao IPs velhos do CSV nao ficam liberados apos troca de link.
  const source = live.length > 0 ? 'vm_live' : 'secret_static';
  const allowed = live.length > 0 ? live : allowedOfficeIps(env);
  if (allowed.length === 0) return null;
  const ip = clientIp(req);
  if (allowed.includes(ip)) return null;
  scoreTimLog('warn', 'office_network_denied', {
    ip: ip.slice(0, 45),
    allowed_count: allowed.length,
    allowlist_source: source,
  });
  await recordAccessAudit(env, req, auth, 'office_network_denied', true, {
    allowed_count: allowed.length,
    allowlist_source: source,
  });
  return json(
    {
      error:
        'Consulta TIM é exclusiva para funcionários 3F. Este acesso foi registrado para auditoria.',
      code: 'OFFICE_NETWORK_REQUIRED',
    },
    403,
  );
}

/** Log estruturado sem PII (CPF só mascarado). */
function scoreTimLog(
  level: 'info' | 'warn' | 'error',
  event: string,
  fields: Record<string, unknown>,
) {
  const line = JSON.stringify({
    ts: new Date().toISOString(),
    level,
    component: 'score-tim',
    event,
    ...fields,
  });
  if (level === 'error') console.error(line);
  else if (level === 'warn') console.warn(line);
  else console.log(line);
}

export async function onRequestPost(context: { request: Request; env: Env }) {
  if (!(await allowRateDistributed(context.env, clientIp(context.request), 'score-tim-post', 60_000, 20))) {
    return json({ error: 'Rate limit. Aguarde um instante.' }, 429);
  }
  const auth = await authorizeTim(context.request, context.env);
  if (!auth.ok) return json({ error: auth.error }, auth.status);

  const cfg = botConfig(context.env);
  if (!cfg) {
    return json(
      { error: 'Consulta TIM não configurada (SCORE_TIM_BASE_URL / SCORE_TIM_API_KEY).' },
      503,
    );
  }

  const body = (await context.request.json().catch(() => null)) as Record<
    string,
    unknown
  > | null;
  if (!body || typeof body !== 'object') {
    return json({ error: 'JSON inválido.' }, 400);
  }

  const cpf = digitsOnly(String(body.cpf || ''), 11);
  const telefone = digitsOnly(String(body.telefone || ''), 11);
  const nome = clampPersonName(String(body.nome || ''), MAX_NAME);
  const nome_mae = clampPersonName(String(body.nome_mae || ''), MAX_NAME);
  const birthRaw = String(body.data_nascimento || '').trim();
  const data_nascimento = normalizeBirthDate(birthRaw);
  // PDV/regional: DDD do celular prevalece sobre UF enviada.
  const uf = (ufFromPhone(telefone) || String(body.uf || '').trim().toUpperCase());

  if (!isValidCpf(cpf)) {
    return json({ error: 'CPF inválido.' }, 422);
  }
  if (!isValidBrMobile(telefone)) {
    return json(
      {
        error:
          'Celular inválido. Use DDD + 9 dígitos (ex.: 11987654321). Em SP (11) aceite 10 ou 11 dígitos, com ou sem nono dígito.',
      },
      422,
    );
  }
  if (!nome || !nome_mae) {
    return json({ error: 'Nome e nome da mãe são obrigatórios.' }, 422);
  }
  if (!data_nascimento) {
    return json(
      { error: 'Data de nascimento inválida. Use DD/MM/AAAA (16–100 anos).' },
      422,
    );
  }
  if (!UFS.has(uf)) {
    return json({ error: 'UF inválida.' }, 422);
  }

  const forceLive = body.force_live === true || body.force_live === 'true' || body.force_live === 1;
  const payload: Record<string, unknown> = {
    cpf,
    nome,
    data_nascimento,
    nome_mae,
    uf,
    telefone,
    cep: '',
  };
  if (forceLive) {
    payload.force_live = true;
  }

  const net = await assertOfficeNetwork(context.request, context.env, auth);
  if (net) return net;

  let upstream: Response;
  try {
    upstream = await fetch(`${cfg.base}/queries`, {
      method: 'POST',
      headers: botHeaders(cfg.key),
      body: JSON.stringify(payload),
    });
  } catch {
    return json({ error: 'Bot Score_TIM inacessível.' }, 502);
  }

  const data = (await upstream.json().catch(() => ({}))) as {
    query_id?: string;
    detail?: unknown;
    error?: string;
  };

  if (upstream.status === 202 && data.query_id) {
    const body = data as {
      query_id: string;
      queue_depth?: number;
      queue_ahead?: number;
      queue_position?: number;
      cached?: boolean;
    };
    scoreTimLog('info', forceLive ? 'query_force_live' : 'enqueue_ok', {
      query_id: body.query_id,
      cpf_masked: maskCpf(cpf),
      uf,
      queue_depth: body.queue_depth ?? null,
      queue_ahead: body.queue_ahead ?? null,
      cached: Boolean(body.cached),
      force_live: forceLive,
      upstream_status: upstream.status,
    });
    if (Boolean(body.cached) && !forceLive) {
      scoreTimLog('info', 'query_cache_served_ui', {
        query_id: body.query_id,
        cpf_masked: maskCpf(cpf),
      });
    }
    return json(
      {
        query_id: body.query_id,
        cpf_masked: maskCpf(cpf),
        queue_depth: body.queue_depth ?? null,
        queue_ahead: body.queue_ahead ?? null,
        queue_position: body.queue_position ?? null,
        cached: Boolean(body.cached),
      },
      202,
    );
  }

  const detail =
    typeof data.detail === 'string'
      ? data.detail
      : data.error || `Falha ao enfileirar (${upstream.status})`;
  scoreTimLog('warn', 'enqueue_fail', {
    cpf_masked: maskCpf(cpf),
    uf,
    upstream_status: upstream.status,
    error: String(detail).slice(0, 160),
  });
  return json({ error: detail }, upstream.status >= 400 ? upstream.status : 502);
}

type BotCfg = { base: string; key: string };

function statusBodyFromUpstream(
  queryId: string,
  data: Record<string, unknown>,
): Record<string, unknown> {
  return {
    query_id: data.query_id ?? queryId,
    status: data.status,
    phase: data.phase ?? null,
    wait_reason: data.wait_reason ?? null,
    score: data.score ?? null,
    purchase_limit: data.purchase_limit ?? null,
    rejection_reason: data.rejection_reason ?? null,
    outcome_code: data.outcome_code ?? null,
    latency_ms: data.latency_ms ?? null,
    cached: Boolean(data.cached),
    queue_ahead: data.queue_ahead ?? null,
    queue_position: data.queue_position ?? null,
    queue_depth: data.queue_depth ?? null,
    queue_pending: data.queue_pending ?? null,
    queue_processing: data.queue_processing ?? null,
    queue_max: data.queue_max ?? null,
    eta_hint_seconds: data.eta_hint_seconds ?? null,
    eta_hint_query_seconds: data.eta_hint_query_seconds ?? null,
    eta_hint_auth_seconds: data.eta_hint_auth_seconds ?? null,
    session_hot:
      typeof data.session_hot === 'boolean' ? data.session_hot : null,
    session_refreshing:
      typeof data.session_refreshing === 'boolean'
        ? data.session_refreshing
        : null,
  };
}

/** SSE: poll bot a cada ~700ms; heartbeat 15s; prazo AUTH 12 min. */
function streamScoreTimStatus(
  cfg: BotCfg,
  queryId: string,
  signal?: AbortSignal,
): Response {
  const enc = new TextEncoder();
  const deadlineAt = Date.now() + 12 * 60_000;
  const pollMs = 700;
  const heartbeatMs = 15_000;

  const stream = new ReadableStream<Uint8Array>({
    async start(controller) {
      const send = (event: string, payload: unknown) => {
        controller.enqueue(
          enc.encode(`event: ${event}\ndata: ${JSON.stringify(payload)}\n\n`),
        );
      };
      let lastHb = Date.now();
      try {
        while (Date.now() < deadlineAt) {
          if (signal?.aborted) break;
          let upstream: Response;
          try {
            upstream = await fetch(
              `${cfg.base}/queries/${encodeURIComponent(queryId)}`,
              { headers: botHeaders(cfg.key), signal },
            );
          } catch {
            send('error', { error: 'Bot Score_TIM inacessível.', query_id: queryId });
            break;
          }
          if (upstream.status === 404) {
            send('error', {
              status: 'NOT_FOUND',
              query_id: queryId,
              error: 'Consulta não encontrada ou expirada.',
            });
            break;
          }
          const data = (await upstream.json().catch(() => null)) as Record<
            string,
            unknown
          > | null;
          if (!data || (upstream.status !== 200 && upstream.status !== 202)) {
            send('error', {
              error: `Falha ao consultar status (${upstream.status})`,
              query_id: queryId,
            });
            break;
          }
          const body = statusBodyFromUpstream(queryId, data);
          const status = String(data.status || '');
          const terminal =
            /^(APPROVED|REJECTED|FAILED|INDETERMINATE)$/i.test(status);
          if (terminal) {
            scoreTimLog('info', 'stream_done', {
              query_id: queryId,
              status,
              outcome_code: data.outcome_code ?? null,
              cached: Boolean(data.cached),
            });
            send('done', body);
            break;
          }
          send('progress', body);
          if (Date.now() - lastHb >= heartbeatMs) {
            controller.enqueue(enc.encode(`: heartbeat ${Date.now()}\n\n`));
            lastHb = Date.now();
          }
          await new Promise((r) => setTimeout(r, pollMs));
        }
        if (Date.now() >= deadlineAt) {
          scoreTimLog('warn', 'stream_timeout', { query_id: queryId });
          send('error', {
            error: 'Tempo esgotado no stream.',
            query_id: queryId,
          });
        }
      } catch (err) {
        scoreTimLog('error', 'stream_error', {
          query_id: queryId,
          error: err instanceof Error ? err.message.slice(0, 160) : 'Stream falhou',
        });
        try {
          send('error', {
            error: err instanceof Error ? err.message : 'Stream falhou',
            query_id: queryId,
          });
        } catch {
          /* controller fechado */
        }
      } finally {
        try {
          controller.close();
        } catch {
          /* ignore */
        }
      }
    },
  });

  return new Response(stream, {
    status: 200,
    headers: {
      'Content-Type': 'text/event-stream; charset=utf-8',
      'Cache-Control': 'no-cache, no-transform',
      Connection: 'keep-alive',
      'X-Accel-Buffering': 'no',
    },
  });
}

export async function onRequestGet(context: { request: Request; env: Env }) {
  const urlEarly = new URL(context.request.url);
  const streamEarly = urlEarly.searchParams.get('stream');
  const isStream = streamEarly === '1' || streamEarly === 'true';
  // Stream tem budget próprio (poll interno ~1–2 req/s por consulta).
  const rateOk = isStream
    ? await allowRateDistributed(
        context.env,
        clientIp(context.request),
        'score-tim-stream',
        60_000,
        40,
      )
    : await allowRateDistributed(
        context.env,
        clientIp(context.request),
        'score-tim-get',
        60_000,
        120,
      );
  if (!rateOk) {
    return json({ error: 'Rate limit. Aguarde um instante.' }, 429);
  }
  const auth = await authorizeTim(context.request, context.env);
  if (!auth.ok) return json({ error: auth.error }, auth.status);

  const url = urlEarly;
  const noticeAck = url.searchParams.get('notice_ack');
  if (noticeAck === '1' || noticeAck === 'true') {
    await recordAccessAudit(
      context.env,
      context.request,
      auth,
      'office_network_notice_ack',
      false,
      { source: 'consulta_tim_notice_modal' },
    );
    return json({ ok: true, event: 'office_network_notice_ack' });
  }

  const net = await assertOfficeNetwork(context.request, context.env, auth);
  if (net) return net;

  const cfg = botConfig(context.env);
  if (!cfg) {
    return json(
      { error: 'Consulta TIM não configurada (SCORE_TIM_BASE_URL / SCORE_TIM_API_KEY).' },
      503,
    );
  }

  const lookup = url.searchParams.get('lookup');
  const queueSnap = url.searchParams.get('queue');
  const cpf = digitsOnly(url.searchParams.get('cpf') || '', 11);
  const queryId = (url.searchParams.get('query_id') || '').trim();

  if (queueSnap === '1' || queueSnap === 'true') {
    let upstream: Response;
    try {
      upstream = await fetch(`${cfg.base}/queue`, { headers: botHeaders(cfg.key) });
    } catch {
      scoreTimLog('error', 'queue_unreachable', {});
      return json({ error: 'Bot Score_TIM inacessível.' }, 502);
    }
    const data = (await upstream.json().catch(() => null)) as Record<string, unknown> | null;
    if (!upstream.ok || !data) {
      scoreTimLog('warn', 'queue_upstream_fail', { upstream_status: upstream.status });
      return json(
        { error: `Falha ao ler fila (${upstream.status})` },
        upstream.status >= 400 ? upstream.status : 502,
      );
    }
    return json({
      status: data.status ?? 'ok',
      queue_depth: Number(data.queue_depth ?? 0),
      pending: Number(data.pending ?? 0),
      processing: Number(data.processing ?? 0),
      queue_max: Number(data.queue_max ?? 0),
      eta_hint_seconds: Number(data.eta_hint_seconds ?? 22),
      eta_hint_query_seconds:
        data.eta_hint_query_seconds != null
          ? Number(data.eta_hint_query_seconds)
          : undefined,
      eta_hint_auth_seconds:
        data.eta_hint_auth_seconds != null
          ? Number(data.eta_hint_auth_seconds)
          : undefined,
      session_hot:
        typeof data.session_hot === 'boolean' ? data.session_hot : undefined,
      session_refreshing:
        typeof data.session_refreshing === 'boolean'
          ? data.session_refreshing
          : undefined,
    });
  }

  if (lookup === '1' || lookup === 'true') {
    if (!isValidCpf(cpf)) {
      return json({ error: 'CPF inválido para lookup.' }, 422);
    }
    let upstream: Response;
    try {
      upstream = await fetch(
        `${cfg.base}/lookup?cpf=${encodeURIComponent(cpf)}`,
        { headers: botHeaders(cfg.key) },
      );
    } catch {
      return json({ error: 'Bot Score_TIM inacessível.' }, 502);
    }
    const data = await upstream.json().catch(() => ({ found: false }));
    return json(data, upstream.ok ? 200 : upstream.status);
  }

  if (!queryId || queryId.length > 80 || !/^[a-zA-Z0-9_-]+$/.test(queryId)) {
    return json({ error: 'query_id obrigatório.' }, 422);
  }

  if (isStream) {
    scoreTimLog('info', 'stream_open', { query_id: queryId });
    return streamScoreTimStatus(cfg, queryId, context.request.signal);
  }

  let upstream: Response;
  const tUpstream = Date.now();
  try {
    upstream = await fetch(`${cfg.base}/queries/${encodeURIComponent(queryId)}`, {
      headers: botHeaders(cfg.key),
    });
  } catch {
    scoreTimLog('error', 'status_unreachable', {
      query_id: queryId,
      upstream_ms: Date.now() - tUpstream,
    });
    return json({ error: 'Bot Score_TIM inacessível.' }, 502);
  }
  const upstreamMs = Date.now() - tUpstream;

  if (upstream.status === 404) {
    // ID ausente/expirado: NÃO fingir PROCESSING (poll deve parar).
    let depth = 0;
    let pending = 0;
    let processing = 0;
    try {
      const qRes = await fetch(`${cfg.base}/queue`, { headers: botHeaders(cfg.key) });
      const qData = (await qRes.json().catch(() => null)) as Record<string, unknown> | null;
      if (qRes.ok && qData) {
        depth = Number(qData.queue_depth ?? 0);
        pending = Number(qData.pending ?? 0);
        processing = Number(qData.processing ?? 0);
      }
    } catch {
      /* best-effort */
    }
    scoreTimLog('warn', 'query_not_found', { query_id: queryId, queue_depth: depth });
    return json(
      {
        status: 'NOT_FOUND',
        query_id: queryId,
        error: 'Consulta não encontrada ou expirada.',
        queue_ahead: null,
        queue_position: null,
        queue_depth: depth,
        queue_pending: pending,
        queue_processing: processing,
      },
      404,
    );
  }

  const data = (await upstream.json().catch(() => null)) as Record<
    string,
    unknown
  > | null;
  // 202 = ainda na fila (QUEUED/PROCESSING com progresso)
  if (!data || (upstream.status !== 200 && upstream.status !== 202)) {
    return json(
      { error: `Falha ao consultar status (${upstream.status})` },
      upstream.status >= 400 ? upstream.status : 502,
    );
  }

  const status = String(data.status || '');
  const terminal = /^(APPROVED|REJECTED|FAILED|INDETERMINATE)$/i.test(status);
  // Log enxuto: terminal sempre; PROCESSING só se túnel lento (>800ms).
  if (terminal || upstreamMs >= 800) {
    scoreTimLog(terminal ? 'info' : 'warn', 'status_poll', {
      query_id: queryId,
      status,
      phase: data.phase ?? null,
      wait_reason: data.wait_reason ?? null,
      session_hot:
        typeof data.session_hot === 'boolean' ? data.session_hot : null,
      upstream_status: upstream.status,
      upstream_ms: upstreamMs,
      terminal,
    });
  }

  // Sem planos no payload (UI removida) — reduz superfície e tamanho da resposta.
  return json(
    statusBodyFromUpstream(queryId, data),
    upstream.status === 202 ? 202 : 200,
  );
}
