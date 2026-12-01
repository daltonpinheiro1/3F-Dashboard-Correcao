import { describe, expect, it } from 'vitest';
import {
  baseTimBadgeLabel,
  explainScoreOutcome,
  splitOutcomeCodes,
} from './scoreTimExplain';

describe('scoreTimExplain', () => {
  it('parte composto PERFIL_PRE_PAGO+RESTRICAO_MERCADO e explicita Base TIM', () => {
    const atoms = splitOutcomeCodes('PERFIL_PRE_PAGO+RESTRICAO_MERCADO');
    expect(atoms).toEqual(['PERFIL_PRE_PAGO', 'RESTRICAO_MERCADO']);
    const { factors, headline, clienteTim } = explainScoreOutcome({
      status: 'REJECTED',
      outcome_code: 'PERFIL_PRE_PAGO+RESTRICAO_MERCADO',
    });
    expect(clienteTim).toBe(true);
    expect(baseTimBadgeLabel(clienteTim)).toBe('Base TIM');
    expect(factors[0].code).toBe('CLIENTE_TIM');
    expect(factors[0].title).toMatch(/base tim/i);
    expect(factors[0].detail).toMatch(/base tim/i);
    expect(factors.some((f) => f.code === 'PERFIL_PRE_PAGO')).toBe(true);
    expect(headline).toMatch(/base tim/i);
    expect(headline).toMatch(/restri/i);
  });

  it('caso 0ca0a937: pré-pago + pendência TIM destaca Base TIM', () => {
    const { factors, clienteTim, headline } = explainScoreOutcome({
      status: 'REJECTED',
      outcome_code: 'PERFIL_PRE_PAGO+PENDENCIA_FINANCEIRA_TIM',
      rejection_reason: 'Perfil Pré-Pago. Cliente com pendência financeira na TIM.',
      score: null,
    });
    expect(clienteTim).toBe(true);
    expect(headline).toMatch(/base tim/i);
    expect(factors.map((f) => f.code)).toEqual(
      expect.arrayContaining([
        'CLIENTE_TIM',
        'PERFIL_PRE_PAGO',
        'PENDENCIA_FINANCEIRA_TIM',
      ]),
    );
  });

  it('cadastral traz CTA', () => {
    const { factors } = explainScoreOutcome({
      status: 'REJECTED',
      outcome_code: 'NOME_MAE_DIVERGENTE',
    });
    expect(factors[0].cta).toMatch(/mãe/i);
  });

  it('nome RF não vira nascimento', () => {
    const { factors, headline } = explainScoreOutcome({
      status: 'REJECTED',
      outcome_code: 'NOME_DIVERGENTE',
      rejection_reason: 'Cliente com nome Divergente na Receita Federal.',
    });
    expect(factors[0].code).toBe('NOME_DIVERGENTE');
    expect(factors[0].title).toMatch(/receita/i);
    expect(factors[0].cta).toMatch(/nome/i);
    expect(headline).not.toMatch(/nascimento/i);
  });

  it('APPROVED sem código usa SCORE_APROVADO', () => {
    const { factors } = explainScoreOutcome({ status: 'APPROVED' });
    expect(factors[0].code).toBe('SCORE_APROVADO');
  });

  it('fallback seguro para código desconhecido', () => {
    const { factors } = explainScoreOutcome({
      status: 'REJECTED',
      outcome_code: 'CODIGO_NOVO_XYZ',
      rejection_reason: 'Motivo custom',
    });
    expect(factors[0].detail).toContain('Motivo custom');
  });

  it('BASE_TIM_ATIVA explica número já ativo', () => {
    const { factors, headline, clienteTim } = explainScoreOutcome({
      status: 'REJECTED',
      outcome_code: 'BASE_TIM_ATIVA',
      rejection_reason: 'Numero da simulacao ja ativo na base TIM',
    });
    expect(clienteTim).toBe(true);
    expect(factors[0].code).toBe('BASE_TIM_ATIVA');
    expect(factors[0].detail).toMatch(/ativo/i);
    expect(factors[0].detail).toMatch(/nova linha|outro/i);
    expect(headline).toMatch(/base tim/i);
    expect(headline).toMatch(/ativo/i);
  });

  it('BASE_TIM com score destaca nova linha / outro número', () => {
    const { factors, headline, scoreNovaLinha } = explainScoreOutcome({
      status: 'REJECTED',
      outcome_code: 'BASE_TIM_ATIVA',
      score: 179,
    });
    expect(scoreNovaLinha).toBe(179);
    expect(headline).toMatch(/179/);
    expect(headline).toMatch(/nova linha/i);
    const nova = factors.find((f) => f.code === 'SCORE_NOVA_LINHA');
    expect(nova?.title).toMatch(/179/);
    expect(nova?.title).toMatch(/outro/i);
    expect(nova?.cta).toMatch(/ativo/i);
  });

  it('score aprovado mantém SCORE_APROVADO para o painel', () => {
    const { factors, clienteTim } = explainScoreOutcome({
      status: 'APPROVED',
      outcome_code: 'SCORE_APROVADO',
    });
    expect(factors[0].code).toBe('SCORE_APROVADO');
    expect(clienteTim).toBe(false);
    expect(baseTimBadgeLabel(false)).toBeNull();
  });
});
