# Plano de incorporação — Consulta TIM premium UX

**Data:** 2026-11-30  
**Escopo:** só aba **Consulta TIM** no 3F Dashboard (+ libs/BFF já usados por ela)  
**Fora:** Score_TIM bot, RSA, Crivo, fila SQLite, outros módulos do Dashboard  
**Princípio:** camada visual/copy/layout em cima do que já funciona — zero mudança de contrato HTTP sem gate.

---

## 1. O que já está em produção (não mexer)

| Capacidade | Onde | Regra |
|------------|------|--------|
| Poll adaptativo + SSE com fallback | `scoreTimService.ts`, BFF | intervalos e deadline intactos |
| Timeline Fila → Sessão → Crivo → Desfecho | `consultaTimTimeline.ts` | estados/ids de step estáveis |
| Explain `outcome_code` + modal terminal | `scoreTimExplain.ts` | textos de negócio via explain, não hardcode solto |
| Fila ao vivo + sessão hot/refresh | `ConsultaTimPage` + `/queue` | poll 3s / 8s em consulta |
| Cache dual-track + `force_live` | UI + BFF + bot | Usar cache / Reconsultar |
| Identidade CPF-âncora | `consultaTimIdentity.ts` | trocar celular mantém CPF; outro CPF zera celular |
| SP (11) 10/11 dígitos; erros no campo | `brIdentity.ts` + CSS `aria-invalid` | validação compartilhada Pages+BFF |
| Barra de progresso no form | `#…-consulta-progress` | não remover; só enriquecer |

**Imutáveis de produto/ops:** cookie admin, BFF fail-closed, `SCORE_TIM_*` secrets, túnel `score-tim.dupper.com.br`, horário comercial no bot.

---

## 2. Objetivo deste ciclo

Experiência mais premium **sem** aumentar latência, **sem** alterar desfechos e **sem** regressão de fila/cache/identidade.

Ganhos-alvo (nesta ordem):

1. Foco no progresso durante a consulta (menos “tela morta”)
2. Resultado editorial (clareza do que fazer agora)
3. Fila ao vivo calma fora de consulta
4. Microcopy e motion só onde importa

---

## 3. Fases (ordem obrigatória)

Cada fase = **1 commit (ou PR) + CI gate + smoke humano**. Não empilhar fases no mesmo deploy se a anterior não passou aceite.

### Fase 0 — Baseline e rede de segurança (sem UI nova)

| # | Ação | Gate |
|---|------|------|
| 0.1 | Confirmar `main` Pages = commits recentes (CPF→celular, SP-11, barra) | hard refresh; layout CPF primeiro |
| 0.2 | Smoke: 1 consulta OK + 1 cache + 1 force_live + cancelar espera | sem 502 fila; modal terminal abre |
| 0.3 | Congelar checklist de regressão (abaixo) no PR template / nota do PR | doc versionado |

**Rollback:** nenhum código; só aborta o ciclo se baseline falhar.

---

### Fase 1 — Foco no progresso (UI only)  ← maior ganho / menor risco

**Ideia:** ao `setLoading(true)`, o form perde destaque visual e o bloco de progresso (já existente + timeline da fila) vira âncora sticky **dentro da página**, sem mudar poll/SSE.

| # | Mudança | Arquivos típicos | Não fazer |
|---|---------|------------------|-----------|
| 1.1 | Card “consulta em andamento” sticky sob o hero (reusa `waitProgress`, `timelineSteps`, `queueWaitLabel`, Cancelar) | `ConsultaTimPage.tsx` | novo endpoint |
| 1.2 | Form com `opacity`/overlay leve + `pointer-events` só nos campos (Cancelar e Limpar ficam clicáveis) | idem | `fieldset disabled={loading}` (já proibido pelos invariantes) |
| 1.3 | Manter barra `#consulta-progress` no form **ou** mover para o card sticky **uma** vez — sem duplicar duas barras infinitas | idem | animação que esconde `w-full` de novo |
| 1.4 | Scroll suave já existente → alinhar ao card sticky | idem | `scrollIntoView` agressivo em todo poll |

**Gates:**

```bash
npm run test:unit -- src/lib/consultaTimTimeline.test.ts src/lib/consultaTimIdentity.test.ts
bash scripts/check_consulta_tim_invariants.sh
```

Aceite humano: submit → progresso visível sem scroll caótico; Cancelar espera funciona; resultado terminal ainda abre modal.

**Rollback:** revert do commit da Fase 1 (só TSX). Contrato API intacto.

---

### Fase 2 — Resultado editorial (UI + copy via explain)

**Ideia:** modal/card de desfecho mais “peça”, sem mudar `explainScoreOutcome` sem testes.

| # | Mudança | Arquivos | Não fazer |
|---|---------|----------|-----------|
| 2.1 | Hierarquia: status curto + score grande + 1 CTA principal | `ConsultaTimPage.tsx` (modal) | alterar códigos `outcome_code` no bot |
| 2.2 | CTAs: Nova consulta · Outro celular (foco no tel) · fechar | idem | deep-link externos |
| 2.3 | Se precisar de frase nova, **estender** `scoreTimExplain.ts` + teste | `scoreTimExplain.ts` + `.test.ts` | string solta só no JSX |
| 2.4 | Badge Cliente TIM / fatores: manter lista; só tipografia/espaçamento | idem | esconder fatores |

**Gates:** testes explain existentes + 1 smoke APPROVED e 1 REJECTED/BASE_TIM + INCONCLUSIVO.

**Rollback:** revert commit Fase 2; explain volta ao layout anterior.

---

### Fase 3 — Fila ao vivo compacta

**Ideia:** fora de `loading`, fila em **1 linha** (depth + sessão + Live). Em `loading`, expande Você / À frente / Estimado (já existem).

| # | Mudança | Não fazer |
|---|---------|-----------|
| 3.1 | Collapse/expand controlado por `loading` (CSS/condicional) | mudar intervalo 3s/8s |
| 3.2 | Remover ping agressivo se competir com progresso (opcional, 1 linha) | parar poll da fila |
| 3.3 | Invariante: textos “Fila ao vivo”, “Sessão quente”, Cancelar permanecem greppáveis | renomear sem atualizar `check_consulta_tim_invariants.sh` |

**Gates:** invariants script + smoke com e sem consulta ativa.

**Rollback:** revert commit Fase 3.

---

### Fase 4 — Microcopy de etapas + motion mínimo

| # | Mudança | Não fazer |
|---|---------|-----------|
| 4.1 | Mapear `queueWaitLabel` / fases timeline → frases humanas (Validando… / Consultando crédito… / Montando resultado…) | inventar fases novas no bot |
| 4.2 | 2–3 motions: entrada do card progresso, step ativo, revelação do modal | Lottie/ping em loop na fila |
| 4.3 | Prefers-reduced-motion: desligar motion | motion obrigatório |

**Gates:** timeline tests; visual check reduced-motion.

**Rollback:** revert commit Fase 4 (labels voltam).

---

### Fase 5 (opcional) — Autofill e reconsulta premium

Só depois de 1–4 estáveis em produção ≥ 1 dia útil.

| # | Item | Risco |
|---|------|-------|
| 5.1 | Skeleton curto no autofill pós-CPF | baixo |
| 5.2 | Chip “CPF travado · trocar número” após consulta | baixo (já identidade CPF-âncora) |
| 5.3 | Mensagem BASE_TIM em 1 linha no card (via explain) | médio se copy errada — só com teste |

**Sem** mudar bot. Se precisar de campo novo no JSON, **para** e abre plano à parte com Score_TIM.

---

## 4. O que este plano explicitamente não inclui

- Mudança em RSA, Crivo, worker, watchdog, túnel
- Novo bureau / SLO admin / badge de frescor formal (já “fora” no world-class)
- Feature flag Cloudflare complexa (fases pequenas + revert bastam)
- Redesign global do AdminLayout / outras abas

---

## 5. Checklist de regressão (obrigatório após cada fase)

Funcional:

- [ ] POST consulta com CPF + celular válidos → terminal APPROVED ou REJECTED
- [ ] SP (11) com 10 dígitos e com 11 sem nono dígito → aceita
- [ ] Trocar celular após consulta → CPF/cadastro permanecem
- [ ] Trocar CPF completo → celular zera
- [ ] Cache 24h: Usar cache + Reconsultar Crivo (`force_live`)
- [ ] Cancelar espera no meio do poll/SSE
- [ ] Fila ao vivo sem 502; sessão hot/refresh pill coerente
- [ ] Campo inválido: texto **e** borda vermelha

Técnico:

```bash
# Dashboard
npm run test:unit -- \
  shared/brIdentity.test.ts \
  src/lib/consultaTimIdentity.test.ts \
  src/lib/consultaTimTimeline.test.ts \
  src/lib/scoreTimExplain.test.ts \
  src/lib/scoreTimService.sse.test.ts
bash scripts/check_consulta_tim_invariants.sh
npm run typecheck:app

# Não rodar sync/deploy Score_TIM neste ciclo
```

---

## 6. Critério de “pronto em produção”

Por fase:

1. CI `gate` verde no push `main`
2. Pages Active no commit da fase
3. Smoke humano na aba (lista §5) em horário comercial com bot `health` ok
4. Sem aumento de erros BFF (`422` inesperados / `502` fila) vs baseline do dia

Só então iniciar a fase seguinte.

---

## 7. Ordem resumida

```
Fase 0 baseline
    → Fase 1 progresso sticky (UI)
        → Fase 2 resultado editorial (UI + explain testado)
            → Fase 3 fila compacta (UI)
                → Fase 4 copy + motion
                    → Fase 5 opcional autofill/reconsulta
```

**Entrega 2026-11-30:** Fases **1–4** + Base TIM explícito no resultado (callout/badge/headline) incorporadas em `ConsultaTimPage` + `scoreTimExplain`. Fase 5 permanece opcional.

---

## 8. Relação com planos anteriores

| Doc | Papel |
|------|--------|
| `PLANO_INCORPORACAO_UX_SCORE_WORLD_CLASS.md` | Já entregue (timeline, explain, SSE, dual-track) — **base** |
| `PLANO_CONSULTA_TIM_MELHORIA_CONTINUA.md` | Histórico ops/fila — não reabrir P0–P2 |
| `PLANO_INCORPORACAO_CONSULTA_TIM_V2.md` | Form DDD/CEP — legado |
| **Este doc** | Próximo ciclo **premium UX** empilhado em cima do world-class |

Ponte bot (só se um dia precisar de contrato novo): `Score_TIM/docs/PLANO_INCORPORACAO_UX_SCORE_WORLD_CLASS.md` — neste ciclo **não** alterar o bot.
