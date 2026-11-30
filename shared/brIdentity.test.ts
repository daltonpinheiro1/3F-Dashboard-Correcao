import { describe, expect, it } from 'vitest';
import {
  brMobileError,
  formatBrMobile,
  isValidBrMobile,
  isValidCpf,
  normalizeBirthDate,
  phoneDigits,
  ufFromPhone,
  cpfError,
  birthDateError,
} from './brIdentity';

describe('brIdentity', () => {
  it('formata e valida celular SP', () => {
    expect(formatBrMobile('11987654321')).toBe('(11) 98765-4321');
    expect(isValidBrMobile('(11) 98765-4321')).toBe(true);
    expect(ufFromPhone('11987654321')).toBe('SP');
    expect(phoneDigits('(11) 98765-4321')).toBe('11987654321');
  });

  it('DDD 11 aceita 10 ou 11 dígitos sem exigir nono dígito', () => {
    expect(isValidBrMobile('1187654321')).toBe(true);
    expect(formatBrMobile('1187654321')).toBe('(11) 8765-4321');
    expect(brMobileError('1187654321')).toBeNull();
    expect(isValidBrMobile('11639207465')).toBe(true);
    expect(brMobileError('(11) 63920-7465')).toBeNull();
    expect(brMobileError('118765432')).toMatch(/incompleto|8 ou 9/i);
    // Outros DDDs continuam exigindo 11 com 9.
    expect(isValidBrMobile('2187654321')).toBe(false);
    expect(brMobileError('2187654321')).toMatch(/9 dígitos/i);
  });

  it('rejeita DDD inválido e exige nono dígito fora de SP 11', () => {
    expect(isValidBrMobile('00987654321')).toBe(false);
    expect(brMobileError('')).toMatch(/Informe/);
    expect(isValidBrMobile('21333344445')).toBe(false);
    expect(brMobileError('21333344445')).toMatch(/9 dígitos/i);
  });

  it('sinaliza CPF inválido assim que completa 11 dígitos', () => {
    expect(cpfError('111.111.111-11')).toMatch(/inválido/i);
    expect(cpfError('529.982.247-25')).toBeNull();
  });

  it('mapeia DDD regionais', () => {
    expect(ufFromPhone('84999887766')).toBe('RN');
    expect(ufFromPhone('21988776655')).toBe('RJ');
  });

  it('valida CPF com dígitos verificadores', () => {
    expect(isValidCpf('52998224725')).toBe(true);
    expect(isValidCpf('11111111111')).toBe(false);
    expect(isValidCpf('123')).toBe(false);
    expect(cpfError('529.982.247-25')).toBeNull();
    expect(cpfError('123')).toMatch(/11 dígitos/);
  });

  it('normaliza data de nascimento', () => {
    expect(normalizeBirthDate('15/03/1990')).toBe('15/03/1990');
    expect(normalizeBirthDate('15031990')).toBe('15/03/1990');
    expect(normalizeBirthDate('31/02/1990')).toBeNull();
    expect(normalizeBirthDate('01/01/2015')).toBeNull(); // < 16 anos em 2026
    expect(birthDateError('')).toMatch(/Informe/);
  });
});
