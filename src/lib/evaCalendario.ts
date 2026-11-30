/**
 * Calendário operacional EVA — alinhado a sem_operacao_esperada() do sync
 * e FERIADOS_FIXOS do vigia-externo (sem Páscoa móvel no digest bash; aqui completa).
 */
import { dataBrtIso } from './brt';

const FERIADOS_FIXOS = new Set([
  '01-01',
  '04-21',
  '05-01',
  '09-07',
  '10-12',
  '11-02',
  '11-15',
  '11-20',
  '12-25',
]);

/** Algoritmo de Meeus/Jones/Butcher — dia UTC da Páscoa. */
function pascoaUtc(ano: number): number {
  const a = ano % 19;
  const b = Math.floor(ano / 100);
  const c = ano % 100;
  const d = Math.floor(b / 4);
  const e = b % 4;
  const f = Math.floor((b + 8) / 25);
  const g = Math.floor((b - f + 1) / 3);
  const h = (19 * a + b - d - g + 15) % 30;
  const i = Math.floor(c / 4);
  const k = c % 4;
  const l = (32 + 2 * e + 2 * i - h - k) % 7;
  const m = Math.floor((a + 11 * h + 22 * l) / 451);
  const mes = Math.floor((h + l - 7 * m + 114) / 31);
  const diaMes = ((h + l - 7 * m + 114) % 31) + 1;
  return Date.UTC(ano, mes - 1, diaMes);
}

export function isFeriadoEva(iso: string): boolean {
  const dia = iso.slice(0, 10);
  if (!/^\d{4}-\d{2}-\d{2}$/.test(dia)) return false;
  if (FERIADOS_FIXOS.has(dia.slice(5))) return true;
  const ano = Number(dia.slice(0, 4));
  const p = pascoaUtc(ano);
  const MS = 24 * 60 * 60 * 1000;
  return [-48, -47, -2, 60].some((n) => new Date(p + n * MS).toISOString().slice(0, 10) === dia);
}

/** Domingo (UTC interpretando ISO como calendário civil). */
export function isDomingoEva(iso: string): boolean {
  const dia = iso.slice(0, 10);
  if (!/^\d{4}-\d{2}-\d{2}$/.test(dia)) return false;
  const [y, m, d] = dia.split('-').map(Number);
  // Meio-dia UTC evita edge de fuso no weekday.
  return new Date(Date.UTC(y, m - 1, d, 12)).getUTCDay() === 0;
}

/** Sem operação esperada no calendário (domingo ou feriado nacional do sync). */
export function isSemOperacaoEsperadaDia(iso: string): boolean {
  return isDomingoEva(iso) || isFeriadoEva(iso);
}

export function particionarFaltandoEva(
  faltando: string[],
  hoje = dataBrtIso(),
): { esperados: string[]; anomalias: string[]; hojeAberto: string[] } {
  const esperados: string[] = [];
  const anomalias: string[] = [];
  const hojeAberto: string[] = [];
  for (const raw of faltando) {
    const dia = String(raw || '').slice(0, 10);
    if (!dia) continue;
    if (dia === hoje.slice(0, 10)) {
      hojeAberto.push(dia);
      continue;
    }
    if (isSemOperacaoEsperadaDia(dia)) esperados.push(dia);
    else anomalias.push(dia);
  }
  return { esperados, anomalias, hojeAberto };
}

export function rotuloFaltandoEva(faltando: string[], hoje = dataBrtIso()): string {
  const { esperados, anomalias, hojeAberto } = particionarFaltandoEva(faltando, hoje);
  const partes: string[] = [];
  if (anomalias.length) {
    partes.push(
      `${anomalias.length} dia(s) útil(eis) sem arquivo (${anomalias.slice(0, 3).join(', ')}${
        anomalias.length > 3 ? '…' : ''
      }) — madrugada/EVA reports`,
    );
  }
  if (esperados.length) {
    partes.push(
      `${esperados.length} sem operação esperada (domingo/feriado: ${esperados.slice(0, 3).join(', ')}${
        esperados.length > 3 ? '…' : ''
      })`,
    );
  }
  if (hojeAberto.length) {
    partes.push(`hoje (${hojeAberto[0]}) usa Ao vivo até a selagem`);
  }
  return partes.join(' · ') || 'sem dias faltantes';
}
