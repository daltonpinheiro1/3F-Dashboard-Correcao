/**
 * Regras de identidade Consulta TIM (segurança + UX).
 *
 * CPF é o âncora (imutável na consulta):
 * - Trocar / reconsultar com outro celular mantém o CPF e o cadastro.
 * - Trocar para outro CPF completo (ou apagar CPF completo) zera o celular
 *   e o cadastro — evita reaproveitar o mesmo número em vários CPFs.
 * - Preenchimento inicial: CPF e celular convivem (ordem sugerida: CPF → celular).
 */

export type ConsultaTimIdentityForm = {
  telefone: string;
  cpf: string;
  nome: string;
  data_nascimento: string;
  nome_mae: string;
};

export type IdentityChangeResult = {
  form: ConsultaTimIdentityForm;
  identityBound: boolean;
  lastCompleteCpf: string;
  lastCompletePhone: string;
  /** Limpar resultado/poll/alertas na UI. */
  clearUi: boolean;
};

function emptyCadastro(
  base: Pick<ConsultaTimIdentityForm, 'telefone' | 'cpf'>,
): ConsultaTimIdentityForm {
  return {
    telefone: base.telefone,
    cpf: base.cpf,
    nome: '',
    data_nascimento: '',
    nome_mae: '',
  };
}

export function applyPhoneIdentityChange(input: {
  prev: ConsultaTimIdentityForm;
  nextFormatted: string;
  nextDigits: string;
  prevDigits: string;
  identityBound: boolean;
  lastCompletePhone: string;
  lastCompleteCpf: string;
  isValidPhone: (value: string) => boolean;
}): IdentityChangeResult {
  const {
    prev,
    nextFormatted,
    nextDigits,
    prevDigits,
    identityBound,
    lastCompletePhone,
    lastCompleteCpf,
  } = input;

  if (nextDigits === prevDigits) {
    return {
      form: { ...prev, telefone: nextFormatted },
      identityBound,
      lastCompletePhone,
      lastCompleteCpf,
      clearUi: false,
    };
  }

  const nextComplete = input.isValidPhone(nextFormatted);
  const nextEmpty = nextDigits.length === 0;
  const nextLastPhone = nextComplete
    ? nextDigits
    : nextEmpty
      ? ''
      : lastCompletePhone;

  // Celular muda livremente: CPF permanece (reconsulta / outro MSISDN).
  return {
    form: { ...prev, telefone: nextFormatted },
    identityBound: false,
    lastCompletePhone: nextLastPhone,
    lastCompleteCpf,
    clearUi: true,
  };
}

export function applyCpfIdentityChange(input: {
  prev: ConsultaTimIdentityForm;
  nextFormatted: string;
  nextDigits: string;
  prevDigits: string;
  identityBound: boolean;
  lastCompleteCpf: string;
  lastCompletePhone: string;
}): IdentityChangeResult {
  const {
    prev,
    nextFormatted,
    nextDigits,
    prevDigits,
    identityBound,
    lastCompleteCpf,
    lastCompletePhone,
  } = input;

  if (nextDigits === prevDigits) {
    return {
      form: { ...prev, cpf: nextFormatted },
      identityBound,
      lastCompleteCpf,
      lastCompletePhone,
      clearUi: false,
    };
  }

  const prevComplete = prevDigits.length === 11;
  const nextComplete = nextDigits.length === 11;
  const nextEmpty = nextDigits.length === 0;
  const switchedToOtherCpf =
    nextComplete && Boolean(lastCompleteCpf) && nextDigits !== lastCompleteCpf;

  // Zera celular só quando a identidade CPF muda de fato.
  const clearPhone =
    (nextEmpty && (prevComplete || Boolean(lastCompleteCpf) || identityBound)) ||
    switchedToOtherCpf;

  const nextLastCpf = nextComplete
    ? nextDigits
    : nextEmpty
      ? ''
      : lastCompleteCpf;

  if (clearPhone) {
    return {
      form: emptyCadastro({ cpf: nextFormatted, telefone: '' }),
      identityBound: false,
      lastCompleteCpf: nextLastCpf,
      lastCompletePhone: '',
      clearUi: true,
    };
  }

  // Mesmo CPF (1ª digitação ou tipagem parcial): mantém celular e cadastro.
  return {
    form: { ...prev, cpf: nextFormatted },
    identityBound: false,
    lastCompleteCpf: nextLastCpf,
    lastCompletePhone,
    clearUi: true,
  };
}
