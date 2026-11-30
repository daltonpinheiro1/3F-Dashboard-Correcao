import { describe, expect, it } from 'vitest';
import {
  isDomingoEva,
  isFeriadoEva,
  isSemOperacaoEsperadaDia,
  particionarFaltandoEva,
  rotuloFaltandoEva,
} from './evaCalendario';

describe('evaCalendario', () => {
  it('reconhece feriado fixo Consciência Negra e domingo', () => {
    expect(isFeriadoEva('2026-11-20')).toBe(true);
    expect(isDomingoEva('2026-11-22')).toBe(true);
    expect(isSemOperacaoEsperadaDia('2026-11-20')).toBe(true);
    expect(isSemOperacaoEsperadaDia('2026-11-22')).toBe(true);
    expect(isSemOperacaoEsperadaDia('2026-11-21')).toBe(false);
  });

  it('particiona faltantes: útil vs esperado vs hoje', () => {
    const p = particionarFaltandoEva(
      ['2026-11-20', '2026-11-22', '2026-11-24', '2026-11-30'],
      '2026-11-30',
    );
    expect(p.esperados).toEqual(['2026-11-20', '2026-11-22']);
    expect(p.anomalias).toEqual(['2026-11-24']);
    expect(p.hojeAberto).toEqual(['2026-11-30']);
  });

  it('rótulo não trata domingo como falha de sync', () => {
    const t = rotuloFaltandoEva(['2026-11-22', '2026-11-24'], '2026-11-30');
    expect(t).toContain('sem operação esperada');
    expect(t).toContain('útil');
    expect(t).toContain('2026-11-24');
  });
});
