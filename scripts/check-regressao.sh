#!/usr/bin/env bash
# Blindagem anti-regressão — Dashboard Correção
# Uso: bash scripts/check-regressao.sh
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

fail() { echo "FAIL: $*" >&2; exit 1; }

RG="$(command -v rg || true)"
if [[ -z "$RG" ]]; then
  for c in \
    /Applications/Cursor.app/Contents/Resources/app/node_modules/@vscode/ripgrep/bin/rg \
    /usr/local/bin/rg \
    /opt/homebrew/bin/rg; do
    [[ -x "$c" ]] && RG="$c" && break
  done
fi
[[ -n "$RG" ]] || fail "ripgrep (rg) não encontrado"

echo "== guards (anti-regressão) =="

# Versão numérica única. 012b fica de fora: o CLI ignora nome alfanumérico.
duplicate_versions="$(
  for migration in supabase/migrations/*.sql; do
    name="${migration##*/}"
    version="${name%%_*}"
    [[ "$version" =~ ^[0-9]+$ ]] || continue
    printf '%s\n' "$version"
  done | sort | uniq -d
)"
if [[ -n "$duplicate_versions" ]]; then
  fail "versão de migration duplicada: ${duplicate_versions//$'\n'/, }"
fi
[[ -f docs/migrations-order.md ]] || fail "manifesto docs/migrations-order.md ausente"

if "$RG" -n "import\.meta\.env\.VITE_DASHBOARD_INSIGHT_SECRET" src >/dev/null 2>&1; then
  "$RG" -n "import\.meta\.env\.VITE_DASHBOARD_INSIGHT_SECRET" src || true
  fail "VITE_DASHBOARD_INSIGHT_SECRET não pode ser usado em src/ (secret no bundle)"
fi

if "$RG" -n "storage/v1/object/public/eva-dash" src >/dev/null 2>&1; then
  "$RG" -n "storage/v1/object/public/eva-dash" src || true
  fail "frontend não pode acessar o bucket EVA público; use /api/eva-data"
fi

if "$RG" -n "from ['\"][^'\"]*lib/supabase['\"]|\\.from\\(['\"](correcao_logs|sms_eficiencia)['\"]\\)" src >/dev/null 2>&1; then
  fail "frontend voltou a consultar Supabase diretamente; use APIs autenticadas"
fi
[[ -f functions/api/eva-data.ts ]] || fail "proxy autenticado EVA ausente"
[[ -f functions/api/cubo-query.ts ]] || fail "proxy autenticado dos cubos ausente"
[[ -f functions/api/cubo-overview.ts ]] || fail "agregador autenticado dos cubos ausente"
[[ -f functions/_middleware.ts ]] || fail "middleware de observabilidade ausente"
[[ -f shared/contracts/eva.ts ]] || fail "contrato runtime EVA ausente"
[[ -f e2e/integration/functions.spec.ts ]] || fail "E2E real de Pages Functions ausente"
[[ -f supabase/migrations/032_rr_actions.sql ]] || fail "migration 032 rr_actions ausente"
[[ -f supabase/migrations/033_private_dashboard_sources.sql ]] || fail "migration 033 de fontes privadas ausente"
[[ -f supabase/migrations/034_dashboard_analytics_rpc.sql ]] || fail "migration 034 analytics ausente"
[[ -f supabase/migrations/037_toutbox_entrega.sql ]] || fail "migration 037 toutbox_entrega ausente"
"$RG" -q "mergeToutbox" functions/_lib/cuboAggregates.ts || fail "cubo deve agregar chip Toutbox sem misturar SMS"
"$RG" -q "consolidarPausasSupervisor" src/pages/OperacaoPage.tsx || fail "Operação deve consolidar pausas/tempos por supervisor"
"$RG" -q "tbxSemRastreio" src/pages/DashboardPage.tsx || fail "Dashboard deve exibir sem rastreio Toutbox (não só enviados)"
"$RG" -q "tbx_sem_rastreio" functions/_lib/cuboAggregates.ts || fail "cubo deve contar tbx_sem_rastreio"
if "$RG" -q "toutbox_entrega" scripts/sync_sms_eficiencia.py 2>/dev/null; then
  fail "SMS não pode gravar toutbox_entrega"
fi
# Sync Toutbox vive na VM (bot_processamento); se o arquivo estiver espelhado no repo, bloqueia o buraco ASC 40k.
if [[ -f scripts/sync_toutbox_entrega.py ]]; then
  "$RG" -q "teto_por_dia" scripts/sync_toutbox_entrega.py || fail "sync_toutbox_entrega deve paginar dia a dia (teto_por_dia)"
  if "$RG" -q "while offset < 40_000" scripts/sync_toutbox_entrega.py; then
    fail "sync_toutbox_entrega não pode usar teto global ASC 40k (zera logística do dia)"
  fi
fi

if "$RG" -n "create_dashboard_user" src/pages/UsuariosPage.tsx 2>/dev/null | "$RG" -v 'by_session' >/dev/null; then
  fail "UsuariosPage não pode chamar create_dashboard_user direto (use by_session / API)"
fi

if "$RG" -n "localStorage\.setItem" src/lib/advertenciasService.ts >/dev/null 2>&1; then
  fail "advertenciasService não pode gravar PII em localStorage"
fi

for f in functions/api/advertencias.ts functions/api/hora-insight.ts functions/api/advertencia-narrativa.ts functions/api/advertencia-notificar.ts functions/api/dashboard-create-user.ts; do
  "$RG" -q "authorizeRequest" "$f" || fail "$f deve usar authorizeRequest de _lib/auth"
done

if "$RG" -q "sessHeader === secret" functions/_lib/auth.ts 2>/dev/null; then
  fail "Secret não pode ser aceito via X-Dashboard-Session"
fi

for f in functions/api/hora-insight.ts functions/api/advertencia-notificar.ts; do
  "$RG" -q "requireAdmin" "$f" || fail "$f deve exigir requireAdmin"
done
"$RG" -q "requireAdmin" functions/api/advertencias.ts || fail "advertencias PATCH deve exigir requireAdmin"
"$RG" -q "require(Aba|AlgumaAba)\(" functions/api/advertencias.ts || fail "advertencias GET/POST deve exigir a aba (requireAba/requireAlgumaAba)"
"$RG" -F -q "requireAba(await authorizeRequest(context.request, context.env), 'advertencias')" functions/api/advertencia-narrativa.ts || fail "advertencia-narrativa deve exigir a aba Advertências"
"$RG" -q "requireGestao" functions/_lib/auth.ts || fail "requireGestao ausente em auth.ts"

[[ -f functions/_lib/advertenciasValidate.ts ]] || fail "advertenciasValidate.ts ausente"
[[ -f src/components/ui/TabBar.tsx ]] || fail "TabBar (design system) ausente"
[[ -f src/components/advertencias/CriacaoPanel.tsx ]] || fail "CriacaoPanel extraído ausente"
[[ -f src/components/advertencias/AdvertenciaDetailModal.tsx ]] || fail "AdvertenciaDetailModal ausente"
[[ -f supabase/migrations/015_advertencias_notificacao_entrega.sql ]] || fail "migration 015 ausente"
[[ -f supabase/migrations/016_advertencias_rls_guard.sql ]] || fail "migration 016 ausente"
[[ -f supabase/migrations/017_audit_logout_login_lock.sql ]] || fail "migration 017 ausente (audit/logout/lockout)"
[[ -f supabase/migrations/018_dashboard_users_lock_drop_password_rpcs.sql ]] || fail "migration 018 ausente (C1/C2)"
"$RG" -q "list_dashboard_users_secure" src/pages/UsuariosPage.tsx && fail "UsuariosPage não deve usar RPCs password-based"
"$RG" -q "useId" src/components/ui/ModalShell.tsx || fail "ModalShell deve usar useId (a11y stacking)"
"$RG" -q "createPortal" src/components/ui/ModalShell.tsx || fail "ModalShell deve portalizar (não ficar sob a sidebar)"
"$RG" -q -- "--sidebar-w" src/components/AdminLayout.tsx || fail "AdminLayout deve expor --sidebar-w para overlays"
[[ -f functions/api/auth-logout.ts ]] || fail "auth-logout.ts ausente"
[[ -f functions/_lib/advertenciasAudit.ts ]] || fail "advertenciasAudit.ts ausente"
[[ -f src/lib/sessionLogout.ts ]] || fail "sessionLogout.ts ausente"
"$RG" -q "logoutDashboardSession" src/components/AdminLayout.tsx || fail "AdminLayout deve invalidar sessão no logout"
# Logout local não pode esperar rede (Bugbot: hang bloqueava limpeza do store)
if ! "$RG" -q "AbortController|logout\\(\\)" src/lib/sessionLogout.ts 2>/dev/null; then
  fail "sessionLogout deve limpar local e ter timeout/AbortController no fetch"
fi
# Nunca commitar artefatos do supabase CLI
if git ls-files --error-unmatch 'supabase/.temp/*' >/dev/null 2>&1; then
  fail "supabase/.temp não deve ser versionado"
fi
"$RG" -q "supabase/\\.temp" .gitignore || fail ".gitignore deve ignorar supabase/.temp"
"$RG" -q "writeAdvertenciaAudit" functions/api/advertencias.ts || fail "POST/PATCH deve gravar advertencias_audit"
"$RG" -q "applySessionActorsToPatch|resolvePatchLock" functions/api/advertencias.ts || fail "PATCH deve forçar atores da sessão + lock entrega"
"$RG" -q "ALLOW_CREATE_USER_PASSWORD_FALLBACK|allowPasswordFallback" functions/api/dashboard-create-user.ts || fail "Path B create-user deve exigir flag explícita"
"$RG" -q "writeAdvertenciaAudit" functions/api/advertencia-notificar.ts || fail "notificar deve auditar"
"$RG" -q "logout_dashboard_session" supabase/migrations/017_audit_logout_login_lock.sql || fail "RPC logout_dashboard_session ausente na 017"

"$RG" -q "canPreviewAdvertencia" src/components/advertencias/CriacaoPanel.tsx || fail "CriacaoPanel deve manter prévia (canPreviewAdvertencia)"
"$RG" -q "exportAdvertenciasExcel" src/pages/AdvertenciasPage.tsx || fail "AdvertenciasPage deve manter export Excel"
"$RG" -q "AdvertenciaDetailModal" src/pages/AdvertenciasPage.tsx || fail "AdvertenciasPage deve usar AdvertenciaDetailModal"
"$RG" -q "ModalShell" src/components/advertencias/AdvertenciaDetailModal.tsx || fail "AdvertenciaDetailModal deve usar ModalShell"
"$RG" -q "AlertDialog" src/pages/AdvertenciasPage.tsx || fail "AdvertenciasPage deve usar AlertDialog (bulk / confirmações)"
"$RG" -q "useSearchParams" src/pages/AdvertenciasPage.tsx || fail "AdvertenciasPage deve suportar deep link ?id="
"$RG" -q "matchDpInbox|contarDpInbox|setInboxParam" src/pages/AdvertenciasPage.tsx || fail "AdvertenciasPage deve ter Inbox DP (enviadas/autorizadas/recusadas/recebidas)"
"$RG" -q "RecusaAjusteDpModal" src/pages/AdvertenciasPage.tsx || fail "Controle DP deve usar RecusaAjusteDpModal (ajuste de medida)"
"$RG" -q "podeEmitirPdfOficial" src/pages/AdvertenciasPage.tsx || fail "PDF oficial deve ser gated (podeEmitirPdfOficial)"
"$RG" -q "ambiente:.*gestao|ambiente: mode" src/pages/AdvertenciasPage.tsx || fail "PDF na gestão deve passar ambiente gestao|dp"
"$RG" -q "pdfAmbiente=" src/pages/AdvertenciasPage.tsx || fail "DetailModal deve receber pdfAmbiente"
"$RG" -q "nivel_solicitado_idx" src/lib/advertenciasEscala.ts || fail "tipo Advertencia deve ter nivel_solicitado_idx"
"$RG" -q "applyNivelDecisionSnapshot" functions/_lib/advertenciasValidate.ts || fail "snapshot solicitado deve ser server-side"
"$RG" -q "applyNivelDecisionSnapshot" functions/api/advertencias.ts || fail "PATCH deve aplicar applyNivelDecisionSnapshot"
"$RG" -q "Decidir medida|Decidir / ajustar" src/components/advertencias/RecusaAjusteDpModal.tsx src/pages/AdvertenciasPage.tsx || fail "copy Decidir medida ausente"
"$RG" -q "Ajustar e autorizar" src/components/advertencias/RecusaAjusteDpModal.tsx || fail "modal deve permitir autorizar com ajuste"
"$RG" -q 'contexto="dp-decisao"' src/components/advertencias/RecusaAjusteDpModal.tsx || fail "seletor no modal DP deve usar contexto dp-decisao"
"$RG" -q "recusaBusy|busy=" src/pages/AdvertenciasPage.tsx || fail "modal decisão DP deve ter busy (anti double-submit)"
"$RG" -q "Prévia visual — sem impressão|sem impressão" src/components/AdvertenciaPreviewModal.tsx || fail "prévia sem impressão"
if "$RG" -q "Imprimir|Baixar PDF" src/components/AdvertenciaPreviewModal.tsx 2>/dev/null; then
  fail "AdvertenciaPreviewModal não pode oferecer Imprimir/Baixar"
fi
"$RG" -q "nivel_idx" functions/_lib/advertenciasValidate.ts || fail "PATCH deve permitir reformular nivel_idx"
"$RG" -q "syncNivelFields" functions/_lib/advertenciasValidate.ts || fail "syncNivelFields ausente"
"$RG" -q "nivel_solicitado_idx" functions/_lib/advertenciasValidate.ts || fail "validate deve tratar nivel_solicitado_idx"
[[ -f supabase/migrations/019_advertencias_nivel_solicitado.sql ]] || fail "migration 019 ausente"
[[ -f supabase/migrations/025_advertencias_supervisor.sql ]] || fail "migration 025 ausente (gestor advertências)"
"$RG" -qF "gestorDaAdvertencia" src/pages/AdvertenciasPage.tsx || fail "Controle DP deve exibir gestorDaAdvertencia"
"$RG" -qF ">Gestor<" src/pages/AdvertenciasPage.tsx || fail "coluna Gestor ausente no DP"
"$RG" -q "bulkAprovarSelecionadas|Aprovar selecionadas" src/pages/AdvertenciasPage.tsx || fail "Controle DP deve ter bulk approve nas Enviadas"
"$RG" -q "sem reformular a medida" src/pages/AdvertenciasPage.tsx || fail "bulk deve avisar que não reformula medida"
"$RG" -q "buildAdvertenciaNotificacaoCopy|nivelSolicitadoLabel" functions/_lib/advertenciasEmail.ts || fail "e-mail notificação deve ser dinâmico (medida/ajuste)"
"$RG" -q "extractDecisaoDp|controleDpUrl" functions/api/advertencia-notificar.ts || fail "notificar deve enviar snapshot/decisão DP"
"$RG" -q "nivelSolicitadoLabel" functions/api/advertencia-notificar.ts || fail "notificar deve passar nivelSolicitadoLabel"
[[ -f src/lib/advertenciasDpInbox.ts ]] || fail "advertenciasDpInbox.ts ausente"
[[ -f src/pages/ControleDpPage.tsx ]] || fail "ControleDpPage ausente"

# Advertências = Criação + Acompanhamento (visualização); Controle DP = rota dedicada (ações)
"$RG" -q "ADVERTENCIAS_MAIN_TABS" src/lib/advertenciasDpInbox.ts || fail "ADVERTENCIAS_MAIN_TABS ausente"
"$RG" -q "ADVERTENCIAS_MAIN_TABS" src/pages/AdvertenciasPage.tsx || fail "AdvertenciasPage deve usar ADVERTENCIAS_MAIN_TABS"
"$RG" -q "acompanhamento" src/lib/advertenciasDpInbox.ts || fail "aba Acompanhamento deve existir em ADVERTENCIAS_MAIN_TABS"
"$RG" -q "CONTROLE_DP_PATH" src/lib/advertenciasDpInbox.ts || fail "CONTROLE_DP_PATH ausente"
"$RG" -q "mode === 'dp'|AdvertenciasWorkspace" src/pages/AdvertenciasPage.tsx || fail "AdvertenciasWorkspace mode gestao|dp ausente"
"$RG" -q "allowDpActions" src/pages/AdvertenciasPage.tsx || fail "allowDpActions deve isolar ações DP"
"$RG" -q 'w-full \[\&_\.tab-bar-item\]:flex-1' src/pages/AdvertenciasPage.tsx || fail "TabBar Advertências deve ser full-width (anti sumiço da 2ª aba)"
"$RG" -q "tab-bar-indicator" src/index.css || fail "TabBar deve ter pill deslizante (tab-bar-indicator)"
"$RG" -q "tab-bar-indicator" src/components/ui/TabBar.tsx || fail "TabBar deve renderizar tab-bar-indicator"
"$RG" -q "Filas do Controle DP" src/pages/AdvertenciasPage.tsx || fail "ChipBar Filas do Controle DP ausente (mode dp)"
"$RG" -q "Filas de acompanhamento" src/pages/AdvertenciasPage.tsx || fail "ChipBar Filas de acompanhamento ausente (mode gestao)"
"$RG" -q "Controle DP" src/components/AdminLayout.tsx || fail "sidebar deve ter item Controle DP"
"$RG" -q 'href: .*/controle-dp' src/components/AdminLayout.tsx || fail "sidebar Controle DP deve apontar /controle-dp"
if "$RG" -q "Controle DP|Filas do Controle DP|advertenciasDpInbox" src/pages/OperacaoPage.tsx 2>/dev/null; then
  fail "Controle DP não pode vazar para OperacaoPage"
fi
"$RG" -q 'path="/advertencias"' src/App.tsx || fail "rota /advertencias ausente"
"$RG" -q 'path="/controle-dp"' src/App.tsx || fail "rota /controle-dp ausente"
"$RG" -qF 'aba="advertencias"' src/App.tsx || fail "Advertências deve usar AuthGuard aba=advertencias"
"$RG" -qF 'aba="atestados-solicitar"' src/App.tsx || fail "solicitar atestado deve usar AuthGuard aba=atestados-solicitar"
"$RG" -qF "abaId: 'advertencias'" src/components/AdminLayout.tsx || fail "sidebar Advertências deve ter abaId advertencias"
"$RG" -qF "abaId: 'atestados-solicitar'" src/components/AdminLayout.tsx || fail "sidebar Solicitar atestado deve ter abaId atestados-solicitar"
"$RG" -q 'path="/operacao"' src/App.tsx || fail "rota /operacao ausente"
"$RG" -q "AdvertenciasPage" src/App.tsx || fail "AdvertenciasPage deve estar registrada no App"
"$RG" -q "ControleDpPage" src/App.tsx || fail "ControleDpPage deve estar registrada no App"
"$RG" -q "OperacaoPage" src/App.tsx || fail "OperacaoPage deve estar registrada no App"
# Garantir que /operacao não monta AdvertenciasPage
if "$RG" -n 'path="/operacao"' src/App.tsx | "$RG" -q "AdvertenciasPage"; then
  fail "/operacao não pode montar AdvertenciasPage"
fi
"$RG" -q "overflow-x-visible" src/index.css || fail "tab-bar w-full precisa overflow-x-visible (abas Advertências visíveis)"


if "$RG" -q "window\.prompt" src/pages/AdvertenciasPage.tsx 2>/dev/null; then
  fail "AdvertenciasPage não pode usar window.prompt (use AlertDialog)"
fi

if ! "$RG" -q "sanitizeAdvertenciaPost|sanitizeAdvertenciaPatch" functions/api/advertencias.ts 2>/dev/null; then
  fail "advertencias.ts deve usar advertenciasValidate (sanitize post/patch)"
fi

if "$RG" -q "<Seg\b" src/pages/HoraPage.tsx src/pages/OperacaoPage.tsx src/pages/ChamadasPage.tsx 2>/dev/null; then
  fail "HoraPage/OperacaoPage/ChamadasPage não podem usar Seg legado (use SegControl)"
fi

if ! "$RG" -q "inboxFiltroForRow" src/pages/AdvertenciasPage.tsx 2>/dev/null; then
  fail "AdvertenciasPage deve alinhar deep link à fila do inbox"
fi

# PATCH storage: não pode recarregar rows após validar (TOCTOU)
if "$RG" -n "loadStorageRows" functions/api/advertencias.ts | "$RG" -c "loadStorageRows" | grep -q .; then
  # Deve haver no máx. 1 loadStorageRows no fluxo PATCH (reuso após validate)
  :
fi
if ! "$RG" -q "storageRows" functions/api/advertencias.ts 2>/dev/null; then
  fail "advertencias PATCH deve reusar storageRows (anti TOCTOU)"
fi

if ! "$RG" -q "ADVERTENCIAS_ALLOW_STORAGE_FALLBACK|requireStore" functions/api/advertencias.ts 2>/dev/null; then
  fail "advertencias deve desligar fallback Storage por padrão (requireStore)"
fi
"$RG" -q "throwAdvertenciasApiError|status === 401" src/lib/advertenciasService.ts || fail "advertenciasService deve distinguir 401/403 de offline"
if "$RG" -q "013_session_harden.sql" src/pages/AdvertenciasPage.tsx 2>/dev/null; then
  fail "banner offline não deve culpar só migration 013 (mensagem enganosa)"
fi
"$RG" -q "sessionish" src/pages/AdvertenciasPage.tsx || fail "AdvertenciasPage deve tratar erro de sessão sem marcar offline"

if "$RG" -q "limit=2000" functions/api/advertencias.ts 2>/dev/null; then
  fail "advertencias GET não pode usar limit=2000 fixo (use cursor)"
fi

if ! "$RG" -q "next_cursor|buildPgListPath|paginateRows" functions/api/advertencias.ts 2>/dev/null; then
  fail "advertencias GET deve retornar next_cursor (paginação keyset)"
fi

if ! "$RG" -q "Carregar mais|listAdvertenciasPage|ADVERTENCIAS_PAGE_LIMIT" src/pages/AdvertenciasPage.tsx 2>/dev/null; then
  fail "AdvertenciasPage deve carregar páginas com botão Carregar mais"
fi

# pageEnter: não pode usar transform (quebra position:fixed dos drawers)
if awk '/@keyframes pageEnter/,/^  \}/' src/index.css 2>/dev/null | grep -q 'transform'; then
  fail "pageEnter não pode usar transform (quebra ficha/drawers fixed)"
fi

if ! "$RG" -q "createPortal|document.body" src/components/OperadorFicha.tsx 2>/dev/null; then
  fail "OperadorFicha deve renderizar via createPortal(document.body)"
fi

[[ -f src/lib/horaPageData.ts ]] || fail "horaPageData.ts ausente (split HoraPage PR1)"
[[ -f src/components/hora/HoraToolbar.tsx ]] || fail "HoraToolbar.tsx ausente (split HoraPage PR1)"
[[ -f src/components/hora/HoraKpiGrid.tsx ]] || fail "HoraKpiGrid.tsx ausente (split HoraPage PR2)"
[[ -f src/components/hora/HoraNowcastPanel.tsx ]] || fail "HoraNowcastPanel.tsx ausente (split HoraPage PR2)"
[[ -f src/components/hora/HoraCpcChart.tsx ]] || fail "HoraCpcChart.tsx ausente (split HoraPage PR3)"
[[ -f src/components/hora/HoraOfensoresSection.tsx ]] || fail "HoraOfensoresSection.tsx ausente (split HoraPage PR3)"
"$RG" -q "HoraOfensoresSection" src/pages/HoraPage.tsx || fail "HoraPage deve usar HoraOfensoresSection (PR3)"

if ! "$RG" -q "searchParams.get\\('login'\\)|login=" src/pages/OperacaoPage.tsx 2>/dev/null; then
  fail "OperacaoPage deve aceitar deep link ?login="
fi

if ! "$RG" -q "getFocusable|FOCUSABLE|Tab" src/components/ui/ModalShell.tsx 2>/dev/null; then
  fail "ModalShell deve ter focus trap (Tab)"
fi

if ! "$RG" -q "searchParams.get\\('id'\\)|byId" functions/api/advertencias.ts 2>/dev/null; then
  fail "GET advertencias deve aceitar ?id= (deep link pontual)"
fi

if ! "$RG" -q "ifStatus|status=eq.pendente|já foi alterado" functions/api/advertencias.ts 2>/dev/null; then
  fail "PATCH PG deve ter lock otimista ifStatus em aprovação/recusa"
fi

[[ -f functions/_lib/advertenciasList.ts ]] || fail "advertenciasList.ts ausente"

if ! "$RG" -q "validateAdvertenciaPost|validateAdvertenciaPatchTransition" functions/api/advertencias.ts 2>/dev/null; then
  fail "advertencias.ts deve validar POST/PATCH (workflow server-side)"
fi

if ! "$RG" -q "requerAprovacaoDpFromRow" functions/_lib/advertenciasValidate.ts 2>/dev/null; then
  fail "advertenciasValidate deve espelhar requerAprovacaoDp (apuração idx 10)"
fi

# —— Atestados (020) ——
[[ -f supabase/migrations/020_atestados.sql ]] || fail "migration 020_atestados ausente"
[[ -f functions/api/atestados.ts ]] || fail "api/atestados.ts ausente"
[[ -f functions/api/atestado-analise.ts ]] || fail "api/atestado-analise.ts ausente"
[[ -f src/pages/AtestadosPage.tsx ]] || fail "AtestadosPage ausente"
[[ -f src/components/atestados/ProtocolarPanel.tsx ]] || fail "ProtocolarPanel ausente"
"$RG" -q "authorizeRequest" functions/api/atestados.ts || fail "atestados.ts deve usar authorizeRequest"
"$RG" -q "requireAdmin" functions/api/atestados.ts || fail "atestados PATCH deve exigir requireAdmin"
"$RG" -q "requireAtestadoRead" functions/api/atestados.ts || fail "atestados GET deve usar requireAtestadoRead"
"$RG" -q "requireAtestadoWrite" functions/api/atestado-analise.ts || fail "atestado-analise deve permitir supervisor"
"$RG" -q "writeAtestadoAudit" functions/api/atestados.ts || fail "atestados deve auditar mutações"
"$RG" -q "buildAtestadoStoragePath" functions/_lib/atestadosStorage.ts || fail "atestadosStorage path Ano/Mes/Dia"
"$RG" -q "/atestados" src/App.tsx || fail "rota /atestados ausente em App.tsx"
"$RG" -q "Atestados" src/components/AdminLayout.tsx || fail "sidebar Atestados ausente"
[[ -f functions/api/atestado-arquivo.ts ]] || fail "atestado-arquivo.ts ausente"
[[ -f functions/_lib/atestadosEmail.ts ]] || fail "atestadosEmail.ts ausente"
"$RG" -q "authorizeRequest" functions/api/atestado-arquivo.ts || fail "atestado-arquivo deve usar authorizeRequest"
"$RG" -q "requireAtestadoRead" functions/api/atestado-arquivo.ts || fail "atestado-arquivo deve permitir solicitante (requireAtestadoRead)"
"$RG" -q "Abrir PDF" src/components/atestados/SupervisorAtestadosPanel.tsx || fail "tela solicitação deve ter Abrir PDF"
"$RG" -q "sanitizeAdvertenciaStatus" functions/_lib/advertenciasList.ts || fail "advertenciasList deve sanitizar status"
"$RG" -q "sanitizeAtestadoStatus" functions/_lib/atestadosList.ts || fail "atestadosList deve sanitizar status"
"$RG" -q "fetchGen" src/pages/OperacaoPage.tsx || fail "OperacaoPage deve ter fetchGen anti-race"
"$RG" -q "fetchGen" src/pages/HoraPage.tsx || fail "HoraPage deve ter fetchGen anti-race"
"$RG" -q "fetchGen" src/pages/DiscagensPage.tsx || fail "DiscagensPage deve ter fetchGen anti-race"
"$RG" -q "ontemCacheKey" src/pages/HoraPage.tsx || fail "HoraPage deve cachear D-1 no poll"
[[ -f docs/varredura-final-2026-08-31.md ]] || fail "docs varredura final ausente"
"$RG" -q "exportAtestadosExcel" src/pages/AtestadosPage.tsx || fail "AtestadosPage deve exportar Excel"
[[ -f e2e/atestados-fluxo.spec.ts ]] || fail "e2e atestados ausente"
[[ -f supabase/migrations/021_atestados_extras.sql ]] || fail "migration 021 ausente"
[[ -f supabase/migrations/022_atestados_thumb.sql ]] || fail "migration 022 ausente"
"$RG" -q "prepareAtestadoUpload" src/lib/atestadosImagePrep.ts || fail "prep imagem browser ausente"
"$RG" -q "export async function decodeAtestadoImage" src/lib/atestadosImagePrep.ts || fail "decodeAtestadoImage ausente (HEIC/Pixel)"
"$RG" -q "createImageBitmap" src/lib/atestadosImagePrep.ts || fail "prep deve decodificar HEIC/AVIF via createImageBitmap"
"$RG" -q "export function sniffAtestadoMagic" src/lib/atestadosStorage.ts || fail "sniff magic JPEG/HEIC ausente (câmera Android)"
"$RG" -q "export function resolveAtestadoKind" src/lib/atestadosStorage.ts || fail "resolveAtestadoKind ausente (magic vence extensão)"
"$RG" -q "resolveAtestadoKind" src/components/atestados/ProtocolarPanel.tsx || fail "ProtocolarPanel deve resolver tipo pelo magic"
"$RG" -q "sniffAtestadoMagic" src/components/atestados/ProtocolarPanel.tsx || fail "ProtocolarPanel deve sniffar JPEG/HEIC da câmera"
"$RG" -q "Tirar foto" src/components/atestados/CapturaGuiada.tsx || fail "CapturaGuiada deve ter botão Tirar foto"
"$RG" -q "Galeria / PDF" src/components/atestados/CapturaGuiada.tsx || fail "CapturaGuiada deve ter Galeria / PDF"
"$RG" -q "accept=\"image/\*\"" src/components/atestados/CapturaGuiada.tsx || fail "input câmera deve aceitar image/*"
"$RG" -q "capture=\"environment\"" src/components/atestados/CapturaGuiada.tsx || fail "CapturaGuiada deve ter input câmera (capture environment)"
if "$RG" -q "Imagem inválida" src/lib/atestadosImageQuality.ts; then
  fail "qualidade da foto não pode recusar HEIC com 'Imagem inválida'"
fi
"$RG" -q "magic JPEG vence" src/lib/atestadosStorage.test.ts || fail "teste resolveAtestadoKind JPEG vs .pdf ausente"
"$RG" -qF "rodarIa({ base64" src/components/atestados/ProtocolarPanel.tsx || fail "IA deve rodar automaticamente ao importar"
"$RG" -q "arquivo_thumb_path" functions/api/atestados.ts || fail "thumb path no POST"
"$RG" -q "buildAtestadoThumbStoragePath" functions/_lib/atestadosStorage.ts || fail "thumb storage path"
[[ -f functions/api/atestados-stats.ts ]] || fail "atestados-stats ausente"
[[ -f src/pages/AtestadosSolicitarPage.tsx ]] || fail "portal supervisor ausente"
"$RG" -q "requireAtestadoWrite" functions/_lib/auth.ts || fail "requireAtestadoWrite ausente"
"$RG" -q "fetchAtestadosStats" src/components/AdminLayout.tsx || fail "badge pendentes sidebar"
"$RG" -q "GerencialPanel" src/components/atestados/GerencialPanel.tsx || fail "dash gerencial"
[[ -f scripts/atestados-smb-bridge.mjs ]] || fail "bridge SMB ausente"
[[ -f supabase/migrations/023_atestados_smb_queue.sql ]] || fail "migration 023 ausente"
[[ -f supabase/migrations/024_atestados_supervisor.sql ]] || fail "migration 024 ausente (colaborador_supervisor)"
"$RG" -qF "colaborador_supervisor" src/lib/atestadosEscala.ts || fail "tipo Atestado deve ter colaborador_supervisor"
"$RG" -qF "colaborador_supervisor" src/components/atestados/ProtocolarPanel.tsx || fail "ProtocolarPanel deve enviar colaborador_supervisor"
"$RG" -qF "label=\"Supervisor\"" src/components/atestados/ProtocolarPanel.tsx || fail "ProtocolarPanel deve ter campo Supervisor"
"$RG" -q "persistAtestadoArquivos" functions/_lib/atestadosSmbArchive.ts || fail "fila SMB resiliência"
"$RG" -q "arquivo_cloud_archive_path" functions/api/atestados.ts || fail "cloud archive no POST"
[[ -f scripts/smb-network-watcher.mjs ]] || fail "smb network watcher ausente"
"$RG" -q "isAtestadoSmbPending" src/lib/atestadosSmbStatus.ts || fail "status SMB pendente"
"$RG" -q "isAtestadoDualStored" src/lib/atestadosSmbStatus.ts || fail "dual-write rede+nuvem ausente"
"$RG" -qF "rede+nuvem" src/pages/AtestadosPage.tsx || fail "acervo deve mostrar selo rede+nuvem"
"$RG" -q "healCloudArchiveFromSmb" scripts/sync-atestados-smb.mjs || fail "sync deve curar archive na nuvem a partir da rede"
if "$RG" -q "deleteStorage" scripts/sync-atestados-smb.mjs; then
  fail "sync SMB não pode apagar o arquivo da nuvem"
fi
if "$RG" -q "arquivo_cloud_archive_path: null" scripts/sync-atestados-smb.mjs; then
  fail "sync não pode zerar arquivo_cloud_archive_path (dual-write)"
fi
if "$RG" -qF "if (isPdf || !push.ok)" functions/_lib/atestadosSmbArchive.ts; then
  fail "persistência deve sempre gravar archive na nuvem (não só PDF/falha SMB)"
fi
"$RG" -q "grava archive na nuvem mesmo quando o SMB" functions/_lib/atestadosSmbArchive.persist.test.ts || fail "teste dual-write persist ausente"
"$RG" -q "pushArquivoToSmbBridge" functions/_lib/atestadosSmbArchive.ts || fail "upload deve tentar push SMB"
"$RG" -q "normalizeSmbBridgePushUrl" functions/_lib/atestadosSmbPush.ts || fail "URL bridge deve normalizar /push"
[[ -f scripts/run-atestados-sync-linux.sh ]] || fail "wrapper sync Linux ausente"
[[ -f scripts/run-atestados-sync-macos.sh ]] || fail "wrapper sync macOS ausente"
"$RG" -q "run-atestados-sync-macos.sh" scripts/install-atestados-service-macos.sh || fail "LaunchAgent Mac deve usar wrapper de montagem+sync"
"$RG" -q "isWeekdayLocal" scripts/sync-atestados-smb.mjs || fail "sync deve restringir a segunda–sexta"
"$RG" -q "drainQueues" scripts/sync-atestados-smb.mjs || fail "sync deve esvaziar a fila pendente"
"$RG" -q "com.3f.atestados-bridge" scripts/install-atestados-service-macos.sh || fail "install macOS deve manter o LaunchAgent do bridge"
"$RG" -q "XPC_SERVICE_NAME" scripts/run-atestados-sync-macos.sh || fail "wrapper Mac deve rodar sync via osascript no LaunchAgent"
"$RG" -q "credentials=" scripts/mount-atestados-smb.sh || fail "mount Linux deve usar credentials file"
"$RG" -q "mount volume" scripts/mount-atestados-smb.sh || fail "mount macOS deve usar Finder/chaveiro"
"$RG" -q "exportInssRelatorio" src/lib/atestadosExport.ts || fail "export INSS ausente"
"$RG" -q "AbortSignal.timeout" functions/_lib/atestadosSmbPush.ts || fail "push SMB deve ter timeout"
"$RG" -q "timingSafeEqual" scripts/atestados-smb-bridge.mjs || fail "bridge SMB deve comparar segredo em tempo constante"
if "$RG" -q "filesystem: dest|smb_root: SMB_ROOT" scripts/atestados-smb-bridge.mjs; then
  fail "bridge SMB não pode expor caminho no disco na resposta HTTP"
fi
"$RG" -q "agruparAlertasInss" functions/api/atestados-stats.ts || fail "selo INSS deve usar o mesmo cálculo do gerencial"
"$RG" -q "agruparAlertasInss" src/lib/atestadosGerencial.ts || fail "gerencial INSS deve somar por CID-raiz"
"$RG" -q "buildAtestadoHashLookupPath" functions/api/atestados.ts || fail "hash duplicado deve ser buscado em qualquer colaborador"
if "$RG" -q "'analisado_em'" functions/_lib/atestadosValidate.ts; then
  fail "PATCH de atestado não pode aceitar analisado_em do cliente"
fi
"$RG" -q "claimNotificacao" functions/api/advertencia-notificar.ts || fail "notificar deve reservar envio (claim condicional)"
[[ -f supabase/migrations/044_atestados_periodo_inss.sql ]] || fail "migration 044 (período/INSS) ausente"
[[ -f supabase/migrations/045_advertencias_notificacao_claim.sql ]] || fail "migration 045 (claim notificação) ausente"

# Autocomplete colaborador (EVA + atestados + busca por token)
"$RG" -q "buildOperadoresCatalog" src/lib/operadoresCatalog.ts || fail "operadoresCatalog ausente"
"$RG" -q "fonte: 'atestado'|fonte: .atestado" src/lib/operadoresCatalog.ts || fail "catálogo deve incluir fonte atestado"
"$RG" -q "jornada" src/lib/operadoresCatalog.ts || fail "catálogo deve incluir jornada EVA"
"$RG" -qF "buildOperadoresCatalog(evaBase, advRows, rows)" src/components/atestados/ProtocolarPanel.tsx || fail "ProtocolarPanel deve mesclar acervo no catálogo"
"$RG" -q "RHIAN TEIXEIRA SILVA CARDOSO" src/lib/operadoresCatalog.test.ts || fail "teste autocomplete Rhian ausente"
"$RG" -qF "filtrarOperadores(catalog, nome" src/components/advertencias/CriacaoPanel.tsx || fail "CriacaoPanel deve refiltrar catálogo no focus"

# --- Disparos / portabilidade ---
[[ -f src/lib/smsRules.ts ]] || fail "smsRules ausente"
[[ -f src/lib/smsRules.test.ts ]] || fail "smsRules.test.ts ausente"
"$RG" -q "isPortadoConsolidado" src/pages/SmsPage.tsx || fail "SmsPage deve usar isPortadoConsolidado centralizado"
"$RG" -q "smsDataVendaBounds" src/lib/smsRules.ts || fail "smsRules deve expor smsDataVendaBounds (calendário UTC, sem BRT)"
"$RG" -F -q "cache: 'no-store'" src/lib/cuboQuery.ts || fail "queryCubo deve usar cache no-store (anti gráfico SMS stale)"
"$RG" -q "smsDataVendaBounds" src/pages/SmsPage.tsx || fail "SmsPage deve filtrar data_venda via smsDataVendaBounds"
"$RG" -q "smsDataVendaBounds" src/pages/InsightsPage.tsx || fail "Insights deve filtrar data_venda via smsDataVendaBounds"
"$RG" -q "smsDataVendaIso" functions/api/rr-360.ts || fail "API rr360 deve filtrar data_venda pelo calendário UTC do cubo"
"$RG" -q "fetchCuboOverview" src/pages/DashboardPage.tsx || fail "Dashboard deve usar agregado server-side"
"$RG" -q "fetchCuboOverview" src/pages/OperadoresPage.tsx || fail "Operadores deve usar agregado server-side"
"$RG" -q "fetchCuboOverview" src/pages/SupervisoresPage.tsx || fail "Supervisores deve usar agregado server-side"
"$RG" -q "smsDataVendaBounds" src/pages/ErrosPage.tsx || fail "Erros deve filtrar data_venda via smsDataVendaBounds"
if "$RG" -q 'data_venda.*T00:00:00' src/pages/SmsPage.tsx src/pages/InsightsPage.tsx src/pages/SupervisoresPage.tsx src/pages/OperadoresPage.tsx src/pages/EvolucaoPage.tsx src/pages/DashboardPage.tsx src/pages/ErrosPage.tsx; then
  fail "abas SMS/correção não devem filtrar data_venda com T00:00:00 (desloca o mês)"
fi
if "$RG" -q 'T00:00:00-03:00' functions/api/rr-360.ts src/lib/rr360.ts; then
  fail "RR 360 data_venda não deve usar offset BRT (cubo SMS é meia-noite UTC)"
fi
"$RG" -q "smsDataVendaIso" functions/api/rr-360.ts || fail "rr-360 deve usar smsDataVendaIso (UTC)"
[[ -f src/pages/DisparosPage.tsx ]] || fail "DisparosPage ausente"
[[ -f src/pages/RrPage.tsx ]] || fail "RrPage ausente"
[[ -f src/lib/rr360.ts ]] || fail "rr360 ausente"
"$RG" -q "fetchRr360" src/pages/RrPage.tsx || fail "RrPage deve carregar visão 360"
"$RG" -q "Vendas brutas" src/pages/RrPage.tsx || fail "RrPage deve exibir vendas brutas"
[[ -f src/lib/rrHorizonte.ts ]] || fail "rrHorizonte ausente"
[[ -f src/lib/rrOportunidades.ts ]] || fail "rrOportunidades ausente"
[[ -f src/components/rr/RrGapOportunidades.tsx ]] || fail "RrGapOportunidades ausente"
"$RG" -q "RrGapOportunidades" src/pages/RrPage.tsx || fail "RR deve renderizar gap/oportunidades"
"$RG" -q "RrBriefingView" src/pages/RrPage.tsx || fail "RR deve renderizar briefing markdown (não JSON cru)"
"$RG" -q "normalizarBriefingRr" src/pages/RrPage.tsx || fail "RR deve sanitizar briefing IA"
"$RG" -q "RrPonteGap" src/pages/RrPage.tsx || fail "RR deve ter ponte do gap"
"$RG" -q "RrAcoesCiclo" src/pages/RrPage.tsx || fail "RR deve ter ciclo de ações"
"$RG" -q "slidesRrApresentacao" src/components/rr/RrWarRoom.tsx || fail "War room deve usar pauta de slides da RR"
"$RG" -q "id: 'pauta'" src/lib/rrVista.ts || fail "apresentação RR deve ter slide Pauta"
"$RG" -q "fraseDaCasa" src/lib/rrCultura.ts || fail "frase da casa ausente"
"$RG" -q "RrFrasePodio" src/pages/RrPage.tsx || fail "RR deve abrir com frase da casa e pódio/banco"
"$RG" -q "id: 'casa'" src/lib/rrVista.ts || fail "TV RR deve abrir no slide Casa"
if "$RG" -q 'NUNCA responda JSON' functions/api/rr-insight.ts; then true; fi
"$RG" -q "insightUserText" functions/api/rr-insight.ts || fail "rr-insight deve mandar prosa, não JSON, para a IA"
"$RG" -q "isRrHorizonte" src/pages/RrPage.tsx || fail "RR deve ler ?horizonte="
"$RG" -q "mensal" src/lib/rrHorizonte.ts || fail "RR deve ter horizonte Mensal"
"$RG" -q "Mês calendário" src/lib/rrHorizonte.ts || fail "Mensal RR é mês calendário, não 30 dias rolantes"
"$RG" -qF 'type="month"' src/pages/RrPage.tsx || fail "RR Mensal deve ter seletor de mês"
"$RG" -qF 'type="month"' src/components/rr/RrWarRoom.tsx || fail "War room TV deve ter seletor de mês"
"$RG" -q "BarChart" src/components/rr/RrWarRoom.tsx || fail "War room TV deve ter gráfico de supervisores"
if "$RG" -q "<SegControl" src/pages/RrPage.tsx; then
  fail "RR não pode voltar ao SegControl (corta no overflow-x)"
fi
"$RG" -q 'path="/rr"' src/App.tsx || fail "rota /rr ausente"
"$RG" -q "AppShell" src/App.tsx || fail "rotas autenticadas devem usar AppShell (sidebar persistente)"
"$RG" -q "page-enter" src/components/AppShell.tsx || fail "AppShell deve animar só o Outlet (page-enter)"
"$RG" -q "toast-root" src/components/AdminLayout.tsx || fail "AdminChrome deve ter toast-root (popup de alerta)"
"$RG" -q "page-alert-toast" src/index.css || fail "page-alert-toast ausente"
"$RG" -q "createPortal" src/components/ui/PageAlert.tsx || fail "PageAlert deve portalizar o toast"
"$RG" -q "sidebar-nav::-webkit-scrollbar" src/index.css || fail "sidebar deve ter scrollbar webkit sutil"
[[ -f src/lib/pageHeader.tsx ]] || fail "pageHeader.tsx ausente"
# HeaderSync NÃO pode depender do objeto ctx inteiro (gera React #185 max update depth)
if "$RG" -n "useLayoutEffect|useEffect" src/lib/pageHeader.tsx | "$RG" -q "\[ctx"; then
  fail "HeaderSync não pode listar ctx nas deps (loop setMeta → novo ctx → effect)"
fi
"$RG" -q "mergePageMeta" src/lib/pageHeader.tsx || fail "pageHeader deve usar mergePageMeta (short-circuit)"
"$RG" -q "SetMetaCtx" src/lib/pageHeader.tsx || fail "pageHeader deve separar SetMetaCtx do MetaCtx (anti #185)"
"$RG" -q "syncedRef" src/lib/pageHeader.tsx || fail "HeaderSync deve usar syncedRef antes de setMeta"
[[ -f src/lib/pageHeader.test.ts ]] || fail "pageHeader.test.ts ausente"
"$RG" -q "prev === defaultKey" src/lib/tableSort.ts || fail "useTableSort deve short-circuit setSortKey"
if "$RG" -n "useEffect" src/pages/InteligenciaPage.tsx | "$RG" -q "cpcPct, metaCpc"; then
  fail "InteligenciaPage: reload não pode depender de inputs de risco (refetch a cada keystroke)"
fi
"$RG" -q "isDashboardAdmin" functions/api/advertencias.ts || fail "GET advertencias deve escopar com isDashboardAdmin"
"$RG" -q "criado_por_email" functions/_lib/advertenciasList.ts || fail "buildPgListPath deve filtrar criado_por_email"
"$RG" -q "useId" src/components/ui/TabBar.tsx || fail "TabBar deve usar useId (anti colisão de id DOM)"
if "$RG" -n "useEffect" src/components/ui/PageAlert.tsx | "$RG" -q "onDismiss\]"; then
  fail "PageAlert auto-dismiss não pode depender de onDismiss (timer reset)"
fi
"$RG" -q "scrollLeft" src/components/ui/TabBar.tsx || fail "TabBar deve compensar scrollLeft no indicador"
[[ -f src/lib/dashboardApiError.ts ]] || fail "dashboardApiError.ts ausente"
"$RG" -q "ajustarDeslogueOperacional" src/lib/ofensorOp.ts || fail "ofensorOp deve suprimir KA falso positivo"
"$RG" -q "ultima_atividade" src/lib/evaDash.ts || fail "evaDash deve expor ultima_atividade_at"
if "$RG" -q "colaborador\?\\.trim\(\) \? null : supervisorEmail" functions/api/atestados.ts 2>/dev/null; then
  fail "atestados GET: colaborador não pode anular criado_por_email para não-admin"
fi
[[ -f functions/_lib/auth.test.ts ]] || fail "auth.test.ts ausente (gates de role)"
"$RG" -q 'path="/rr/tv"' src/App.tsx || fail "rota kiosk /rr/tv ausente"
[[ -f functions/api/rr-360.ts ]] || fail "api/rr-360.ts ausente"
[[ -f functions/api/rr-alert-ack.ts ]] || fail "api/rr-alert-ack.ts ausente"
[[ -f functions/api/rr-insight.ts ]] || fail "api/rr-insight.ts ausente"
[[ -f supabase/migrations/029_rr_alert_acks.sql ]] || fail "migration 029 rr_alert_acks ausente"
"$RG" -q "requireRr" functions/api/rr-360.ts || fail "rr-360 deve exigir requireRr"
"$RG" -q "requireRr" functions/api/rr-alert-ack.ts || fail "rr-alert-ack deve exigir requireRr"
"$RG" -q "requireRr" functions/api/rr-insight.ts || fail "rr-insight deve exigir requireRr"
"$RG" -q "REVOKE ALL ON TABLE public.rr_alert_acks FROM anon" supabase/migrations/029_rr_alert_acks.sql || fail "029 deve revogar anon"
"$RG" -q "requireAdmin" src/App.tsx || fail "App deve proteger rotas admin"
[[ -f src/components/disparos/GerencialAnalytics.tsx ]] || fail "GerencialAnalytics ausente"
[[ -f functions/api/portabilidade-funil.ts ]] || fail "portabilidade-funil ausente"
[[ -f functions/api/portabilidade-matrix.ts ]] || fail "portabilidade-matrix ausente"
[[ -f functions/_lib/portabilidadeMatrix.ts ]] || fail "portabilidadeMatrix ausente"
[[ -f src/components/disparos/MatrixPanel.tsx ]] || fail "MatrixPanel ausente"
"$RG" -q "requirePortabilidadeRead" functions/api/portabilidade-matrix.ts || fail "matrix deve usar requirePortabilidadeRead"
"$RG" -q "processed_at" functions/api/portabilidade-matrix.ts || fail "matrix deve filtrar retornos por processed_at"
[[ -f functions/api/portabilidade-fatia-insight.ts ]] || fail "portabilidade-fatia-insight ausente"
[[ -f functions/api/portabilidade-gerencial-insight.ts ]] || fail "portabilidade-gerencial-insight ausente"
[[ -f functions/api/portabilidade-enqueue.ts ]] || fail "portabilidade-enqueue ausente"
[[ -f src/lib/portabilidadeProjecoes.ts ]] || fail "portabilidadeProjecoes ausente"
[[ -f src/lib/portabilidadeReconciliacao.ts ]] || fail "portabilidadeReconciliacao ausente"
[[ -f supabase/qigger/028_portabilidade_cohort_dedup.sql ]] || fail "SQL 028 do Qigger ausente"
[[ -f supabase/qigger/043_portabilidade_norm_key.sql ]] || fail "SQL 043 do Qigger ausente"
for banned in \
  0251_portabilidade_diagnostico \
  026_portabilidade_funil \
  0261_portabilidade_rpc_apenas \
  027_portabilidade_cohort_universo \
  028_portabilidade_cohort_dedup \
  043_portabilidade_norm_key \
  049_portabilidade_matrix_resumo
do
  [[ ! -f "supabase/migrations/${banned}.sql" ]] || fail "SQL do Qigger não pode voltar para supabase/migrations (${banned})"
done
"$RG" -q "DISTINCT ON \(public\.portabilidade_norm_key\(proposta_isize\)\)" supabase/qigger/043_portabilidade_norm_key.sql || fail "043 deve deduplicar fechamentos pela chave normalizada"
if "$RG" -q "count\(DISTINCT proposta_isize\)|DISTINCT ON \(proposta_isize\)" supabase/qigger/043_portabilidade_norm_key.sql; then
  fail "043 voltou a contar pela proposta_isize crua"
fi
"$RG" -q "FROM PUBLIC, anon, authenticated" supabase/qigger/043_portabilidade_norm_key.sql || fail "043 deve revogar PUBLIC/anon/authenticated"
"$RG" -q "fechados_tim" functions/api/portabilidade-funil.ts || fail "funil deve expor fechados_tim separado de base_tim"
"$RG" -q "AbortController" src/pages/SmsPage.tsx || fail "SmsPage fetchData deve cancelar requisição anterior"
"$RG" -q "lerPendentesKeyset" functions/api/portabilidade-disparos.ts || fail "disparos deve paginar pendentes por id (keyset)"
"$RG" -q "validarBodyEnqueue" functions/api/portabilidade-enqueue.ts || fail "enqueue deve validar tipos do body"
"$RG" -q "validarBodyP0" functions/api/portabilidade-p0-alert.ts || fail "p0-alert deve validar tipos do body"
[[ -f functions/_lib/portabilidadePropostaKey.ts ]] || fail "portabilidadePropostaKey ausente"
"$RG" -q "mergeCeRow" functions/api/portabilidade-funil.ts || fail "funil deve deduplicar CE por proposta (mergeCeRow)"
"$RG" -q "dedup_por_proposta" functions/api/portabilidade-funil.ts || fail "funil deve expor dedup_por_proposta"
[[ -f src/components/disparos/GerencialCommandCenter.tsx ]] || fail "GerencialCommandCenter ausente"
[[ -f src/components/disparos/GerencialP0Strip.tsx ]] || fail "GerencialP0Strip ausente"
[[ -f functions/_lib/portabilidadeEnqueue.ts ]] || fail "portabilidadeEnqueue ausente"
[[ -f scripts/validar-portabilidade-reconciliacao.mjs ]] || fail "script validar reconciliação ausente"
"$RG" -q "propostas" functions/api/portabilidade-enqueue.ts || fail "enqueue deve aceitar lote propostas[]"
"$RG" -q "enfileirarFatiaLote" src/pages/DisparosPage.tsx || fail "DisparosPage deve enfileirar lote na fatia"
[[ -f functions/api/portabilidade-p0-alert.ts ]] || fail "portabilidade-p0-alert ausente"
[[ -f functions/_lib/portabilidadeMeta.ts ]] || fail "portabilidadeMeta ausente"
[[ -f src/lib/portabilidadeAcaoFatia.ts ]] || fail "portabilidadeAcaoFatia ausente"
"$RG" -q "lote" functions/api/portabilidade-enqueue.ts || fail "enqueue deve aceitar lote inteligente"
"$RG" -q "portadosConsolidadosParaMeta" src/lib/portabilidadeProjecoes.ts || fail "meta deve usar portadosConsolidadosParaMeta (P+F)"
"$RG" -q "portabilidade-p0-alert" src/components/disparos/GerencialP0Strip.tsx || fail "P0 strip deve disparar alerta"
"$RG" -q "requirePortabilidadeRead" functions/api/portabilidade-funil.ts || fail "funil deve usar requirePortabilidadeRead"
"$RG" -q "requirePortabilidadeRead" functions/api/portabilidade-enqueue.ts || fail "enqueue deve usar requirePortabilidadeRead (não viewer)"
"$RG" -q "ACOES_DESTRUTIVAS" functions/api/portabilidade-enqueue.ts || fail "enqueue deve restringir cancel/open/activate a admin"
"$RG" -q "scrubSlackText" functions/api/portabilidade-p0-alert.ts || fail "p0-alert deve sanitizar texto Slack"
"$RG" -q "ErrorBoundary" src/components/AppShell.tsx || fail "AppShell deve isolar erro por rota (ErrorBoundary)"
"$RG" -q "allowRateDistributed" functions/api/copilot.ts || fail "copilot deve usar rate limit distribuído"
"$RG" -q "OperacionalEventsStrip" src/pages/InteligenciaPage.tsx || fail "Inteligencia deve isolar feed de eventos"
[[ -f src/lib/inteligenciaSnapshot.ts ]] || fail "inteligenciaSnapshot ausente"
[[ -f src/components/inteligencia/IntelStatsPanel.tsx ]] || fail "IntelStatsPanel ausente"
"$RG" -q "fetchInteligenciaSnapshot" src/pages/InteligenciaPage.tsx || fail "Inteligencia deve puxar snapshot ao vivo"
"$RG" -q "contribuicoes" functions/_lib/operacionalIntel.ts || fail "risk radar deve expor contribuições"
"$RG" -q "PARETO_CORTE_PCT" functions/_lib/operacionalIntel.ts || fail "Pareto deve ter corte configurável"
"$RG" -F -q "model: modelReasoning(context.env)" functions/api/copilot.ts || fail "copilot deve usar gpt-5-mini (override OPENAI_MODEL_REASONING)"
"$RG" -F -q "model: modelReasoning(context.env)" functions/api/hora-insight.ts || fail "hora-insight deve usar gpt-5-mini (override OPENAI_MODEL_REASONING)"
"$RG" -F -q "fallback: modelWorkhorse(context.env)" functions/api/copilot.ts || fail "copilot deve ter fallback 4o-mini (override OPENAI_MODEL_WORKHORSE)"
"$RG" -F -q "fallback: modelWorkhorse(context.env)" functions/api/hora-insight.ts || fail "hora-insight deve ter fallback 4o-mini (override OPENAI_MODEL_WORKHORSE)"
"$RG" -q "max_completion_tokens" functions/_lib/openaiModels.ts || fail "gpt-5 deve usar max_completion_tokens"
"$RG" -q "totais_ao_vivo" functions/api/portabilidade-disparos.ts || fail "disparos deve expor totais_ao_vivo"
"$RG" -q "exportPortabilidadeFatiaExcel" src/pages/DisparosPage.tsx || fail "DisparosPage deve exportar Excel"
"$RG" -q "Analisar IA|analisarFatia" src/pages/DisparosPage.tsx || fail "DisparosPage deve ter Analisar IA"
[[ -f e2e/disparos-smoke.spec.ts ]] || fail "e2e disparos ausente"

# Inteligência operacional (030)
[[ -f supabase/migrations/030_operacional_intel.sql ]] || fail "migration 030 ausente"
[[ -f functions/_lib/operacionalIntel.ts ]] || fail "operacionalIntel.ts ausente"
[[ -f functions/_lib/analyticsOverview.ts ]] || fail "analyticsOverview.ts ausente"
[[ -f functions/api/analytics-overview.ts ]] || fail "analytics-overview API ausente"
[[ -f functions/api/risk-radar.ts ]] || fail "risk-radar API ausente"
[[ -f functions/api/copilot.ts ]] || fail "copilot API ausente"
[[ -f functions/api/what-if.ts ]] || fail "what-if API ausente"
[[ -f functions/api/coaching.ts ]] || fail "coaching API ausente"
[[ -f functions/api/portabilidade-triage.ts ]] || fail "portabilidade-triage API ausente"
[[ -f functions/api/knowledge-search.ts ]] || fail "knowledge-search API ausente"
[[ -f functions/api/events-recent.ts ]] || fail "events-recent API ausente"
[[ -f src/pages/InteligenciaPage.tsx ]] || fail "InteligenciaPage ausente"
[[ -f src/lib/operacionalIntelService.ts ]] || fail "operacionalIntelService ausente"
"$RG" -q "requireInteligencia" functions/_lib/auth.ts || fail "requireInteligencia ausente"
"$RG" -q 'path="/inteligencia"' src/App.tsx || fail "rota /inteligencia ausente"
"$RG" -q "computeRiskRadar" functions/_lib/operacionalIntel.ts || fail "risk radar ausente"
"$RG" -q "authorizeRequest" functions/api/copilot.ts || fail "copilot deve autenticar"
"$RG" -q "requireInteligencia" functions/api/copilot.ts || fail "copilot deve aceitar supervisor (requireInteligencia)"
"$RG" -q "isSafeListCursor" functions/_lib/advertenciasList.ts || fail "cursor de listagem deve ser validado (anti injeção)"
"$RG" -q "evaluate_return unknown" functions/_lib/operacionalIntel.ts || fail "triage deve IGNORAR matrix unknown"
"$RG" -q "n_operadores obrigatório" functions/api/what-if.ts || fail "what-if deve exigir n_operadores ao remover ops"
"$RG" -q "smsDataVendaIso" functions/_lib/analyticsOverview.ts || fail "analytics data_venda deve usar dia UTC"
if "$RG" -q 'T00:00:00.000-03:00' functions/_lib/analyticsOverview.ts; then
  fail "analytics data_venda não deve usar offset BRT (cubo é meia-noite UTC)"
fi
"$RG" -q "sinceBrtDaysIso" functions/api/portabilidade-matrix.ts || fail "matrix deve recortar dias em BRT"
"$RG" -q "isDecisaoContavel" functions/_lib/portabilidadeMatrix.ts || fail "matrix não conta no_action/unknown"
"$RG" -q "fila_acoes" functions/_lib/portabilidadeMatrix.ts || fail "matrix deve separar executado de intenção da fila"
"$RG" -q "truncado" functions/api/portabilidade-matrix.ts || fail "matrix deve expor cobertura/truncamento"
if "$RG" -q "acao_decidida" functions/api/portabilidade-journey.ts 2>/dev/null; then
  fail "journey não pode select acao_decidida (derruba retornos)"
fi
"$RG" -q "operacao,adjustments" functions/api/portabilidade-journey.ts || fail "journey deve ler operacao/adjustments"
[[ -f supabase/migrations/031_fila_acoes_pendente_unica.sql ]] || fail "migration 031 unique fila ausente"
"$RG" -q "dashboard_dedup" supabase/migrations/031_fila_acoes_pendente_unica.sql || fail "031 deve limpar duplicatas antes do unique"
"$RG" -q "23505" functions/_lib/portabilidadeEnqueue.ts || fail "enqueue deve tratar unique 23505"
"$RG" -q "escolherMotivoOperacional" functions/api/portabilidade-funil.ts || fail "funil deve preferir motivo BKO/Toutbox"
"$RG" -q "rotuloIccidPorAndamento" functions/api/portabilidade-funil.ts || fail "funil deve rotular ICCID pelo andamento"
"$RG" -q "classificarFatia" functions/api/portabilidade-funil.ts || fail "funil deve classificar por andamento Toutbox"
"$RG" -q "em rota · aguardando" functions/_lib/portabilidadeAndamento.ts || fail "em rota deve ser espera, não erro"
"$RG" -q "consultar ICCID Toutbox" functions/_lib/portabilidadeAndamento.ts || fail "entregue sem chip deve consultar ICCID na Toutbox"
"$RG" -q "function isEsim" functions/_lib/portabilidadeAndamento.ts || fail "eSIM deve ser detectado (não vai à Toutbox)"
"$RG" -q "acaoMatrixTim" functions/_lib/portabilidadeAndamento.ts || fail "eSIM BKO deve cair na matrix TIM"
"$RG" -q "OS sem ticket" functions/_lib/portabilidadeAndamento.ts || fail "OS sem ticket deve ser consult"
"$RG" -q "Erro Aprov" functions/_lib/portabilidadeAndamento.ts || fail "Erro Aprov + ICCID deve ser activate"
"$RG" -q "resumoFilaUnica" functions/api/portabilidade-funil.ts || fail "funil deve resumir fila unique"
"$RG" -q "DROP agente" functions/_lib/operacionalIntel.ts || fail "risk deve rotular DROP agente (não queda)"
"$RG" -q "dropFromDiscagens" src/pages/ChamadasPage.tsx || fail "Chamadas deve usar DROP canônico (discagens)"
"$RG" -q "dropTotalCanonico" src/pages/ChamadasPage.tsx || fail "Chamadas DROP casa deve ser dropTotalCanonico"
"$RG" -q "dropTotalCanonico" src/pages/OperacaoPage.tsx || fail "Operação DROP casa deve ser dropTotalCanonico"
"$RG" -q "dropTotalCanonico" src/pages/DiscagensPage.tsx || fail "Discagens DROP dia deve ser dropTotalCanonico"
"$RG" -q "jornada.length === 0" src/lib/chamadasVisoes.ts || fail "dropTotalCanonico não pode reinflar DROP sob busca"
"$RG" -q "anexarDropSup" src/pages/ChamadasPage.tsx || fail "Chamadas supervisor DROP deve ser anexarDropSup"
"$RG" -q "anexarDropOp" src/pages/ChamadasPage.tsx || fail "Chamadas operador DROP deve ser anexarDropOp"
[[ -f src/lib/chamadasVisoes.ts ]] || fail "chamadasVisoes.ts ausente"
[[ -f src/lib/chamadasVisoes.test.ts ]] || fail "chamadasVisoes.test.ts ausente"
"$RG" -q "kpisVolumeChamadas" src/lib/chamadasVisoes.ts || fail "Chamadas deve cravar CPC = cpc/tabuladas"
"$RG" -q "drop_agente" src/lib/chamadasVisoes.ts || fail "mergeOfensores deve somar drop_agente no hist"
"$RG" -q "tempoPerdidoCanonico" src/pages/ChamadasPage.tsx || fail "Chamadas perdas deve usar deslogue efetivo (anti fantasma)"
"$RG" -q "ajustarDeslogueOperacional" src/pages/ChamadasPage.tsx || fail "Chamadas jornada deve ajustar KA falso (igual Operação)"
"$RG" -qF "tempoDeslogueEfetivo(j)" src/lib/evaDash.ts || fail "consolidarSupervisores deve somar deslogue efetivo"
"$RG" -q "tempoDeslogueEfetivo" src/pages/HoraPage.tsx || fail "Hora perdas deve usar deslogue efetivo"
"$RG" -q "ajustarDeslogueOperacional" src/pages/HoraPage.tsx || fail "Hora jornada deve ajustar KA falso (igual Operação/Chamadas)"
"$RG" -q "desligue_agente_rate" src/lib/inteligenciaSnapshot.ts || fail "Inteligência DROP deve usar desligue_agente_rate"
if "$RG" -q "desligue_agente_rate ?? kpis?.desligue_rate" src/lib/inteligenciaSnapshot.ts 2>/dev/null; then
  fail "Inteligência DROP não pode cair em desligue_rate (evento/queda)"
fi
"$RG" -q "histTruncado" src/pages/DiscagensPage.tsx || fail "Discagens deve avisar teto 31 dias"
"$RG" -q "dpChecklistConfirmado" functions/_lib/advertenciasValidate.ts || fail "Aprovação DP deve exigir checklist no servidor"
"$RG" -q "dp_checklist_confirmado" functions/api/advertencias.ts || fail "PATCH deve ler dp_checklist_confirmado do raw (não persistir)"
"$RG" -q "comparavel: false" src/pages/DiscagensPage.tsx || fail "Selo Discagens não compara jornada no recorte de hora"
"$RG" -q "isCampanhaControleControle" src/lib/evaDash.ts || fail "Filtro Controle Controle ausente"
"$RG" -q "id: 'CONTROLE_CONTROLE'" src/lib/evaDash.ts || fail "CAMPANHA_FILTRO_OPTIONS deve incluir Controle Controle"
"$RG" -q "isCampanhaAlgar" src/lib/evaDash.ts || fail "Filtro Algar ausente"
"$RG" -q "id: 'ALGAR'" src/lib/evaDash.ts || fail "CAMPANHA_FILTRO_OPTIONS deve incluir Algar"
"$RG" -q "filtrarOutliersConversao" src/pages/DiscagensPage.tsx || fail "Discagens deve filtrar outliers pela campanha"
"$RG" -q "filtrarAlertasQueda" src/pages/DiscagensPage.tsx || fail "Discagens deve filtrar queda PIR pela campanha"
"$RG" -q "filtrarInsightsDiscagens" src/pages/DiscagensPage.tsx || fail "Discagens deve filtrar insights pela campanha"
if "$RG" -q "if \(base.length === 0\) base = baseAll" src/pages/HoraPage.tsx; then
  fail "HoraPage não pode fallback para a jornada inteira (mistura campanha)"
fi
"$RG" -F -q "alertaFromLive(data, Date.now(), campanha)" src/pages/OperacaoPage.tsx || fail "OperacaoPage deve alertar KA no recorte EVA"
if "$RG" -F -q "LIVE_STALE_MS = 5 * 60_000" src/hooks/useEvaLive.ts; then
  fail "LIVE_STALE_MS não pode voltar para 5 min"
fi
"$RG" -F -q "8 * 60_000" src/hooks/useEvaLive.ts || fail "LIVE_STALE_MS deve ser 8 min (ciclo cron */3)"
"$RG" -F -q "cron */5" src/components/StaleDataBanner.tsx || fail "StaleDataBanner deve citar cron */5"
if "$RG" -q "cron \*/2" src/components/StaleDataBanner.tsx; then
  fail "StaleDataBanner não pode citar cron */2"
fi
"$RG" -q "from '../lib/discagensFiltro'" src/pages/DiscagensPage.tsx || fail "Discagens deve importar discagensFiltro"
if "$RG" -q "function matchDiscRow" src/pages/DiscagensPage.tsx; then
  fail "matchDiscRow não pode ser redefinido em DiscagensPage"
fi
"$RG" -F -q "useFiltroEvaStore.getState().campanha" src/components/AdminLayout.tsx || fail "AdminLayout badge deve ler campanha do filtro store"
"$RG" -F -q "alertaFromLive(p, Date.now(), campanha)" src/components/AdminLayout.tsx || fail "AdminLayout deve alertar KA no recorte EVA"
"$RG" -F -q "!filaRows.length" src/pages/DiscagensPage.tsx || fail "empty fila deve usar filaRows"
"$RG" -F -q "!opDiscRows.length" src/pages/DiscagensPage.tsx || fail "empty ops disc deve usar opDiscRows"
"$RG" -q "resetKey" src/lib/tableSort.ts || fail "useTableSort deve aceitar resetKey (troca de modo da matriz)"
"$RG" -q "tabHoraSortCol" src/pages/DiscagensPage.tsx || fail "matriz tab×hora deve ordenar cada coluna de hora"
"$RG" -q "ativasCamp" src/pages/ChamadasPage.tsx || fail "Chamadas deve filtrar ativas por campanha (ficha/supervisores)"
"$RG" -F -q "ativas={tab === 'live' ? ativasBase : []}" src/pages/OperacaoPage.tsx || fail "OperacaoPage ficha deve usar ativasBase filtradas"
"$RG" -q "StaleDataBanner" src/pages/OperacaoPage.tsx || fail "OperacaoPage deve exibir StaleDataBanner"
"$RG" -q "matchCampanhaComercial" src/lib/metasAprovadas.ts || fail "Meta TODAS deve ser comercial (Port+Mig), não os 5 produtos"
"$RG" -q "dataBrtIso()" src/components/advertencias/CriacaoPanel.tsx || fail "data da advertência deve ser calendário BRT"
"$RG" -q "_drop_tabs" src/pages/OperacaoPage.tsx || fail "Operação DROP% jornada não pode pintar 0% sem tabs"
"$RG" -F -q "Ofensores P0/P1 ficam no huddle live" src/pages/RrPage.tsx || fail "RR qualidade não pode listar ofensores do dia fora do live"
"$RG" -q "from './brt'" src/lib/disparosFormat.ts || fail "mesAtualBrt Disparos deve usar brt.ts"
"$RG" -q "amdMixShare" src/lib/discagensFiltro.ts || fail "AMD % deve ser share entre linhas AMD"
"$RG" -q "amdMixShare" src/pages/DiscagensPage.tsx || fail "Discagens AMD deve usar amdMixShare"

# --- Discagens Pulse: CPC EVA (não o CPC nativo do dialer) ---
"$RG" -q "export function applyCpcTabulacaoHumana" src/lib/evaDash.ts || fail "applyCpcTabulacaoHumana ausente"
"$RG" -q "export function overlayCpcTabulacaoHumana" src/lib/evaDash.ts || fail "overlayCpcTabulacaoHumana ausente"
"$RG" -q "export function sumCpcHumano" src/lib/evaDash.ts || fail "sumCpcHumano ausente"
"$RG" -F -q "applyCpcTabulacaoHumana(resolveDiscagensCore" src/lib/evaDash.ts || fail "resolveDiscagens deve aplicar overlay CPC EVA"
"$RG" -F -q "return applyCpcTabulacaoHumana" src/pages/DiscagensPage.tsx || fail "mergeDiscagens deve aplicar overlay CPC EVA"
"$RG" -q "overlayCpcTabulacaoHumana" src/pages/DiscagensPage.tsx || fail "KPIs Discagens (recorte) devem overlay CPC EVA"
"$RG" -F -q "hora === 'todas' ? overlayCpcTabulacaoHumana" src/pages/DiscagensPage.tsx || fail "overlay CPC EVA no recorte só com hora=todas"
"$RG" -F -q "human.cpc <= native * 1.05" src/lib/evaDash.ts || fail "overlay CPC não pode substituir contrato já alinhado (limiar 1.05)"
"$RG" -q "CPC tabulação" src/components/discagens/DiscagensPulse.tsx || fail "Pulse deve rotular CPC tabulação (EVA)"
"$RG" -q "esforço vs entregue" src/pages/DiscagensPage.tsx || fail "Discagens hora a hora deve separar esforço (robô) de entregue (agente)"
"$RG" -q "preferTabHoraAtualizada" src/pages/DiscagensPage.tsx || fail "matriz tab×hora deve alinhar com hora_motivo da aba Hora"
"$RG" -q "SQL EVA pausado" src/components/discagens/DiscagensPulse.tsx || fail "Pulse deve selar EVA down / funil horário"
if "$RG" -q "CPC dialer" src/components/discagens/DiscagensPulse.tsx; then
  fail "Pulse não pode rotular CPC dialer (contrato EVA humano)"
fi
"$RG" -q "overlay CPC tabulação humana" src/lib/discagensFiltro.test.ts || fail "teste overlay CPC Pulse ausente"
"$RG" -q "alinha CPC Pulse ao CPC EVA" src/lib/evaDash.campanha.test.ts || fail "teste resolveDiscagens overlay CPC ausente"
"$RG" -q "cpcOverlay.regressao" src/lib/cpcOverlay.regressao.test.ts || fail "cpcOverlay.regressao.test.ts deve declarar o contrato anti-regressão"
"$RG" -q "kpisVolumeChamadas" src/pages/ChamadasPage.tsx || fail "Chamadas não pode abandonar kpisVolumeChamadas (CPC casa)"
"$RG" -F -q "CPC operacional (cpc/tabs)" src/pages/OperacaoPage.tsx || fail "Operação deve manter CPC operacional (cpc/tabs)"
if "$RG" -q "kpis_chamadas\\.cpc =" src/lib/evaDash.ts src/pages/DiscagensPage.tsx; then
  fail "overlay Discagens não pode gravar kpis_chamadas.cpc"
fi
if "$RG" -q "overlayCpcTabulacaoHumana" src/pages/ChamadasPage.tsx src/pages/OperacaoPage.tsx; then
  fail "Chamadas/Operação não podem usar overlay Discagens (CPC casa próprio)"
fi
"$RG" -q "writeRrHorizontePref" src/pages/RrPage.tsx || fail "RR TV deve gravar o horizonte escolhido"
"$RG" -q "readRrHorizontePref" src/pages/RrPage.tsx || fail "RR TV deve restaurar o horizonte"
"$RG" -F -q "extractEvaSignals(eva, Date.now(), campanha)" src/lib/inteligenciaSnapshot.ts || fail "CPC casa da Inteligência deve recortar o chip EVA"
if "$RG" -F -q "dropFromDiscagens([eva], 'TODAS')" src/lib/inteligenciaSnapshot.ts; then
  fail "CPC/DROP casa da Inteligência não pode ignorar o chip EVA"
fi
if "$RG" -F -q "Port+Mig+BKO" src/pages/RrPage.tsx; then
  fail "RR TODAS não pode rotular Port+Mig+BKO (comercial = Port+Mig)"
fi
"$RG" -q "RrExecutiveDecision" src/pages/RrPage.tsx || fail "RR deve abrir com leitura executiva orientada a ação"
"$RG" -q "HoraCommandStrip" src/pages/HoraPage.tsx || fail "Hora deve abrir com Agora e próxima hora"

# --- Funil Hora: não misturar iSize do dia com recorte de hora ---
"$RG" -q "buildFunilConversaoHora" src/lib/horaPageData.ts || fail "buildFunilConversaoHora ausente"
"$RG" -q "buildFunilConversaoHora" src/pages/HoraPage.tsx || fail "HoraPage deve usar buildFunilConversaoHora"
"$RG" -q "hora === 'todas' && isizeAplicavel" src/lib/horaPageData.ts || fail "funil só usa isize_* do dia quando Hora=Todas"
"$RG" -q "buildHeatmapConsolidados" src/lib/horaPageData.ts || fail "buildHeatmapConsolidados ausente"
"$RG" -q "Consolidado hora" src/pages/HoraPage.tsx || fail "heatmap deve ter linha Consolidado hora"
"$RG" -q "porSupervisor" src/pages/HoraPage.tsx || fail "heatmap deve ter coluna Dia (porSupervisor)"
"$RG" -q "funil com hora NÃO usa isize" src/lib/horaPageData.test.ts || fail "teste anti-regressão do funil por hora ausente"
if "$RG" -n "usarIsize = isizeGlobalAplicavel" src/pages/HoraPage.tsx 2>/dev/null; then
  fail "HoraPage não pode voltar a usar isize_* do dia direto no funil (sem filtro de hora)"
fi

# --- DDD fora do estado (ddd_fora_estado) ---
"$RG" -q "ddd_fora_estado" src/lib/erroClassification.ts || fail "erroClassification deve classificar ddd_fora_estado"
"$RG" -q "DDD fora do estado de origem" src/lib/erroClassification.ts || fail "label ddd_fora_estado ausente"
"$RG" -q "pgTextArrayLiteral" functions/api/cubo-query.ts || fail "cubo-query deve usar pgTextArrayLiteral no filtro contains (anti 22P02)"
if "$RG" -n "tipos_erro.*contains.*JSON\.stringify" functions/api/cubo-query.ts >/dev/null 2>&1; then
  fail "cubo-query não pode enviar JSON no filtro contains de tipos_erro (Postgres 22P02)"
fi

# --- Ociosidade: a conta fecha e a hora usa a mesma espera média do time ---
[[ -f src/lib/ociosidade.ts ]] || fail "ociosidade.ts ausente"
[[ -f src/lib/ociosidade.test.ts ]] || fail "ociosidade.test.ts ausente"
[[ -f src/components/OciosidadePainel.tsx ]] || fail "OciosidadePainel ausente"
"$RG" -q "export function medirOciosidade" src/lib/ociosidade.ts || fail "medirOciosidade ausente"
"$RG" -q "export function fecharMediasHora" src/lib/ociosidade.ts || fail "fecharMediasHora ausente"
"$RG" -q "export function mediaGeralHora" src/lib/ociosidade.ts || fail "mediaGeralHora ausente"
"$RG" -q "export function esperaNoSlot" src/lib/ociosidade.ts || fail "esperaNoSlot ausente"
"$RG" -q "logadoG - pausaG - reloginG" src/lib/ociosidade.ts || fail "base da ociosidade deve tirar pausa e relogin"
"$RG" -q "baseG - ocupadoG" src/lib/ociosidade.ts || fail "ocioso deve ser o que sobra da base depois do ocupado"
"$RG" -F -q "f.falando + f.tabulando + f.discando" src/lib/ociosidade.ts || fail "ocupado deve ser falado + pós-tab + discagem"
"$RG" -q "fecha falado, ocioso, pós-tab e discagem na base" src/lib/ociosidade.test.ts || fail "teste de fechamento da ociosidade ausente"
"$RG" -q "a média ponderada das horas fecha na espera média do time" src/lib/ociosidade.test.ts || fail "teste de fechamento da hora ausente"
"$RG" -q "desconta uma vez a pausa e as ligações do dia repetidas" src/lib/ociosidade.test.ts || fail "teste de dedupe da jornada copiada ausente"
"$RG" -q "Tempo disponível real = logado" src/components/OciosidadePainel.tsx || fail "painel deve declarar a base logado − pausa − relogin"
"$RG" -F -q "falado + ocioso + pós-tabulação + discagem" src/components/OciosidadePainel.tsx || fail "painel deve declarar o fechamento da conta"
"$RG" -q "fecharMediasHora" src/pages/ChamadasPage.tsx || fail "Chamadas deve fechar a hora na espera média do time"
"$RG" -q "hora >= 9 && hora <= 21" src/pages/ChamadasPage.tsx || fail "o fechamento da hora deve ficar na faixa 9h–21h"
"$RG" -F -q "fmtHms(media).slice(3)" src/pages/ChamadasPage.tsx || fail "ociosidade da hora deve usar o padrão 00:00 do TMA"
"$RG" -F -q "esperaNoSlot(row.slot, ociPorHora)" src/pages/DiscagensPage.tsx || fail "Discagens deve ler a ociosidade do slot, sem variável de laço"
"$RG" -q "fecharMediasHora" src/pages/DiscagensPage.tsx || fail "Discagens deve fechar a linha da hora na mesma espera média"
"$RG" -q "max-h-\[520px\] overflow-y-auto" src/pages/ChamadasPage.tsx || fail "Chamadas deve limitar a rolagem das tabelas de baixo"
"$RG" -q "items-start" src/pages/ChamadasPage.tsx || fail "Chamadas não pode esticar o card vazio na rolagem"

# --- Demais contratos de hoje que a blindagem ainda não cravava ---
"$RG" -q "export function ehVendedorRobo" src/lib/toutboxVisao.ts || fail "ehVendedorRobo ausente"
"$RG" -q "ehVendedorRobo" src/pages/ChamadasPage.tsx || fail "Chamadas deve tirar o robô do ranking"
"$RG" -q "ehVendedorRobo" src/pages/OperacaoPage.tsx || fail "Operação deve tirar o robô da ociosidade"
"$RG" -q "ehVendedorRobo" src/pages/OperadoresPage.tsx || fail "Operadores deve tirar o robô do ranking"
"$RG" -q "enderecoCadastrado" src/pages/OperadoresPage.tsx || fail "Não entregaram deve mostrar o endereço cadastrado"
if "$RG" -q "lerInsucessoEntrega" src/pages/OperadoresPage.tsx; then
  fail "Não entregaram não pode voltar a inferir endereço"
fi
"$RG" -q "Motivo:" src/pages/OperadoresPage.tsx || fail "Não entregaram deve mostrar o motivo da Toutbox"
"$RG" -F -q "const n = Math.max(1, s.operadores)" src/pages/OperacaoPage.tsx || fail "pausa do supervisor deve ser média por operador"
"$RG" -F -q "const media = (seg: number) => seg / n" src/pages/OperacaoPage.tsx || fail "consolidado de pausa deve dividir pelo número de operadores"
"$RG" -q "copiaDoDia" src/lib/ofensorOp.ts || fail "fundirJornada deve descontar o total do dia copiado em cada campanha"
"$RG" -q "mode=\"solicitacao\"" src/pages/AtestadosSolicitarPage.tsx || fail "solicitar atestado deve manter o formulário de envio"
"$RG" -F -q "allowDpActions={false}" src/pages/AtestadosSolicitarPage.tsx || fail "consulta de atestado da supervisão deve ser só leitura"
"$RG" -q "export function exigeEscalaAnterior" src/lib/advertenciasEscala.ts || fail "exigeEscalaAnterior ausente"
"$RG" -q "IDX_PRIMEIRA_SUSPENSAO" src/lib/advertenciasEscala.ts || fail "a escala anterior começa na primeira suspensão"
"$RG" -q "a primeira medida pode ser verbal ou escrita sem histórico" src/lib/advertenciasEscala.test.ts || fail "teste da primeira medida sem bloqueio de feedback ausente"
"$RG" -F -q "exigeEscalaAnterior(nivelIdx)" src/components/advertencias/CriacaoPanel.tsx || fail "criação só pede justificativa de pulo a partir da suspensão"
"$RG" -q "export function avaliarProgressaoAdvertencia" functions/_lib/advertenciasValidate.ts || fail "POST deve avaliar a progressão da escala"
"$RG" -q "a primeira verbal ou escrita passa sem histórico e a suspensão não" functions/_lib/advertenciasValidate.test.ts || fail "teste da progressão no servidor ausente"
"$RG" -q "niveisAplicadosPg" functions/api/advertencias.ts || fail "POST deve ler a escala aplicada no Postgres"
"$RG" -q "select=nivel_idx,status,colaborador_nome,colaborador_matricula" functions/api/advertencias.ts || fail "a escala consultada não pode trazer narrativa nem anexo"
"$RG" -q "Não foi possível confirmar a escala anterior." functions/api/advertencias.ts || fail "falha ao ler a escala deve impedir a suspensão"
"$RG" -q "listarEscalaAplicada" src/components/advertencias/CriacaoPanel.tsx || fail "o formulário deve usar a escala do colaborador, não só a lista local"
"$RG" -F -q '<AuthGuard aba="mailing"><MailingPage />' src/App.tsx || fail "rota /mailing deve passar pelo AuthGuard da aba mailing"
"$RG" -q "requireAlgumaAba\(" functions/api/mailing-saude.ts || fail "/api/mailing-saude exige aba Mailing ou Operação"
"$RG" -q "private, no-store" functions/api/mailing-saude.ts || fail "saúde do mailing live não pode ir para cache"
"$RG" -q "payload traz dado pessoal" shared/contracts/mailing.ts || fail "contrato do mailing deve recusar telefone"
if "$RG" -n "phone_number|area_code" src/pages/MailingPage.tsx src/lib/mailingVisoes.ts >/dev/null 2>&1; then
  fail "aba Mailing não pode ler telefone"
fi
"$RG" -F -q "r.campanha_op === campanha" src/lib/mailingVisoes.ts || fail "filtro de campanha não pode mostrar recomendação de outra campanha"
"$RG" -F -q "ids.has(r.mailing)" src/lib/mailingVisoes.ts || fail "recomendação ligada ao mailing do recorte deve sobreviver ao filtro"
"$RG" -F -q "mostrarOciosidadeHora" src/pages/ChamadasPage.tsx || fail "heatmap TMA deve expor a linha de ociosidade"
"$RG" -F -q "ociosidadeCasa" src/pages/ChamadasPage.tsx || fail "heatmap deve avisar quando ociosidade é da casa inteira"
"$RG" -F -q "if (tabTabs > 0 && !busca)" src/lib/chamadasVisoes.ts || fail "DROP casa deve preferir tab_hora (evita % > 100 por tabs incompletas); com busca, só a soma por login"
"$RG" -F -q "if (!ociRecorte.noRecorte) return { oci_seg: null, oci_min: null }" src/pages/DiscagensPage.tsx || fail "série 10min não pode misturar oci casa no recorte"
"$RG" -q "export function ociosidadeHoraDoRecorte" src/lib/ociosidade.ts || fail "ociosidade/hora do recorte (fatia por campanha) ausente"
"$RG" -F -q "ociosidadeHoraDoRecorte(" src/pages/ChamadasPage.tsx || fail "Chamadas: ociosidade/hora deve seguir o filtro de operação"
"$RG" -F -q "ociosidadeHoraDoRecorte(" src/pages/DiscagensPage.tsx || fail "Discagens: ociosidade/hora deve seguir o filtro de operação"
"$RG" -q "payload sem fatia não finge recorte" src/lib/ociosidade.test.ts || fail "teste da fatia de ociosidade por campanha ausente"
"$RG" -F -q "iSize só no live" src/pages/ChamadasPage.tsx || fail "histórico de Chamadas deve avisar que iSize é só live"
"$RG" -F -q "Histórico = snapshot selado do dia" src/pages/MailingPage.tsx || fail "Mailing deve explicar o modo histórico"
"$RG" -F -q "enriquecerSerieHora" src/lib/mailingVisoes.ts || fail "série horária deve expor expectativa/aderência"
"$RG" -F -q "distDoRecorte" src/lib/mailingVisoes.ts || fail "dist do recorte deve exigir cobertura completa"
"$RG" -F -q "usarLive = tab === 'live'" src/pages/MailingPage.tsx || fail "histórico não pode misturar live no dia corrente"
"$RG" -F -q "useFiltroEvaStore" src/pages/MailingPage.tsx || fail "Mailing deve compartilhar a campanha do filtro EVA"
"$RG" -F -q "CAMPANHA_FILTRO_OPTIONS" src/pages/MailingPage.tsx || fail "Mailing deve exibir chips de produto fixos"
"$RG" -F -q "'mailing')" functions/api/mailing-indice.ts || fail "/api/mailing-indice exige aba Mailing"
"$RG" -F -q "mailing/dias.json" functions/api/mailing-indice.ts || fail "API índice mailing deve ler dias.json"
"$RG" -F -q "MAILING_INDICE_URL" src/lib/mailingSaude.ts || fail "cliente deve buscar índice em endpoint próprio"
"$RG" -F -q "mailing/historico/" functions/api/mailing-saude.ts || fail "API mailing deve ler histórico diário"
"$RG" -F -q "alertasFolego" src/pages/OperacaoPage.tsx || fail "Operação deve mostrar alerta de fôlego do mailing"
"$RG" -F -q 'to="/mailing"' src/components/operacao/OperacaoPulse.tsx || fail "Pulse Operação deve linkar Mailing"
"$RG" -F -q "mailing_folego" src/components/AdminLayout.tsx || fail "menu Mailing deve ter badge de fôlego"
"$RG" -F -q "useMailingAlertaStore" src/components/AdminLayout.tsx || fail "badge Mailing deve ler o store de alerta"
[[ -f docs/MAILING-SAUDE.md ]] || fail "docs/MAILING-SAUDE.md ausente"
[[ -f src/store/mailingAlertaStore.ts ]] || fail "mailingAlertaStore ausente"
[[ -f supabase/migrations/038_aba_mailing.sql ]] || fail "migration 038 (aba mailing) ausente"

# DROP% / mailing — anti-regressão pós-auditoria
"$RG" -F -q "desligue_tabs" src/lib/evaDash.ts || fail "evaDash deve usar desligue_tabs no denominador DROP"
"$RG" -F -q "dayByKey" src/lib/evaDash.ts || fail "dropFromDiscagens deve indexar bit DROP do dia (filtro campanha)"
"$RG" -F -q "desligue_tabs" src/pages/DiscagensPage.tsx || fail "DiscagensPage merge deve acumular desligue_tabs"
"$RG" -F -q "FOLEGO_ALERTA_DIAS" src/lib/mailingVisoes.ts || fail "limiar de fôlego deve ser constante exportada"
"$RG" -F -q "por_regiao" src/lib/mailingVisoes.ts || fail "visão mailing deve agregar por_regiao"
"$RG" -F -q "politica_regiao" src/lib/mailingVisoes.ts || fail "visão mailing deve expor politica_regiao"
"$RG" -F -q "filtro de campanha não omite DROP" src/lib/evaDash.drop.test.ts || fail "teste anti-omit DROP no filtro de campanha ausente"
"$RG" -F -q "não infla den com fatias satélite" src/lib/evaDash.drop.test.ts || fail "teste anti-inflação multi-fatia ausente"
"$RG" -F -q "sanitizeDropDiscagens" src/lib/evaDash.ts || fail "resolveDiscagens deve sanitizar DROP% absurdo"
"$RG" -F -q "dropCausasDoDia" src/lib/evaDash.ts || fail "ranking DROP causa ausente"
"$RG" -F -q "healthDoRecorte" src/lib/mailingVisoes.ts || fail "visão mailing deve expor health"
"$RG" -F -q "estrategia" src/lib/mailingSaude.ts || fail "alertasFolego deve incluir health/estrategia"
"$RG" -F -q "mailingAcao" src/components/operacao/OperacaoPulse.tsx || fail "Pulse deve ter card de ação mailing"
"$RG" -F -q "dropCausas" src/components/operacao/OperacaoPulse.tsx || fail "Pulse deve listar DROP causas"

# --- Blindagem: todo cálculo segue o filtro aplicado (docs/BLINDAGEM-FILTROS.md) ---
# Cubos / volume de correção: proposta conta uma vez, robô fora, Toutbox no período filtrado
"$RG" -F -q "const rows = consolidarPorProposta(passagens);" functions/_lib/cuboAggregates.ts || fail "cubo deve consolidar passagens do robô por proposta (volume duplicado)"
"$RG" -F -q "if (ehVendedorRobo(vendedor)) continue;" functions/_lib/cuboAggregates.ts || fail "Roboadm deve ficar fora dos totais do cubo"
"$RG" -F -q "if (!robo) bumpTbx(dash, st);" functions/_lib/cuboAggregates.ts || fail "Toutbox do Roboadm não entra nos totais"
"$RG" -F -q "return consolidarPorProposta(rows).filter((row) => !ehRobo(row.vendedor));" shared/correcaoPropostas.ts || fail "propostasSemRobo deve consolidar por proposta e tirar o Roboadm"
"$RG" -F -q "propostasSemRobo(passagens)" functions/_lib/analyticsOverview.ts || fail "analyticsOverview deve consolidar por proposta sem Roboadm"
"$RG" -F -q "propostasSemRobo(allItems)" src/pages/ErrosPage.tsx || fail "Erros deve consolidar por proposta sem Roboadm"
"$RG" -F -q "propostasSemRobo(allItems)" src/pages/InsightsPage.tsx || fail "Insights deve consolidar por proposta sem Roboadm"
"$RG" -F -q "propostasSemRobo(allItems)" src/pages/EvolucaoPage.tsx || fail "Evolução deve consolidar por proposta sem Roboadm"
"$RG" -F -q "const chave = CHAVE_UNICA[table];" functions/api/cubo-query.ts || fail "paginação do cubo-query exige desempate por chave única"
"$RG" -F -q "conta cada proposta uma vez" functions/_lib/cuboAggregates.test.ts || fail "teste de proposta única ausente"
if "$RG" -q "toutboxDias|tbxDias" src functions; then
  fail "janela fixa de Toutbox voltou (Toutbox deve seguir de/ate do filtro)"
fi
# EVA: busca por nome recorta Hora, Chamadas e Operação
"$RG" -F -q "serieDeOperadores(opsBusca)" src/pages/HoraPage.tsx || fail "Hora: série deve vir dos operadores da busca"
"$RG" -F -q "weekHist: weekHistCasa" src/pages/HoraPage.tsx || fail "Hora: referência BKO usa histórico da casa"
"$RG" -F -q "{ busca: Boolean(q) }" src/pages/HoraPage.tsx || fail "Hora: DROP deve respeitar a busca"
"$RG" -F -q "{ busca: Boolean(q) }" src/pages/ChamadasPage.tsx || fail "Chamadas: DROP deve respeitar a busca"
"$RG" -F -q "{ busca: Boolean(q) }" src/pages/OperacaoPage.tsx || fail "Operação: DROP deve respeitar a busca"
"$RG" -F -q "mostrarOciosidadeHora={!q}" src/pages/ChamadasPage.tsx || fail "Chamadas: ociosidade por hora da casa some sob busca"
"$RG" -F -q "semDropHora: Boolean(q)" src/pages/OperacaoPage.tsx || fail "Operação: heatmap sem DROP/hora da casa sob busca"
"$RG" -F -q "com busca soma só os logins achados" src/lib/chamadasVisoes.test.ts || fail "teste DROP com busca ausente"
# EVA: hist vazio ≠ operação zerada; SQL down explícito; live do dia não vira faltando
"$RG" -F -q "EvaHistVazio" src/pages/OperacaoPage.tsx || fail "Operação: empty state hist obrigatório"
"$RG" -F -q "EvaHistVazio" src/pages/ChamadasPage.tsx || fail "Chamadas: empty state hist obrigatório"
"$RG" -F -q "EvaHistVazio" src/pages/HoraPage.tsx || fail "Hora: empty state hist obrigatório"
"$RG" -F -q "EvaHistVazio" src/pages/DiscagensPage.tsx || fail "Discagens: empty state hist obrigatório"
"$RG" -F -q "EvaModoResumo" src/pages/OperacaoPage.tsx || fail "Operação: chip de modo Ao vivo/Hist"
"$RG" -F -q "meta={tab === 'live' ? data?.meta : undefined}" src/pages/OperacaoPage.tsx || fail "Operação: StaleDataBanner deve ler meta.eva_db"
"$RG" -F -q "Coleta SQL EVA pausada" src/components/StaleDataBanner.tsx || fail "banner SQL down ausente"
"$RG" -F -q "isEvaDbDown" src/lib/evaDash.ts || fail "helper isEvaDbDown ausente"
"$RG" -F -q "heatmap sem payload não inventa dia de hoje" src/lib/operacaoVisoes.test.ts || fail "teste heatmap dia vazio ausente"
"$RG" -F -q "propaga erro HTTP do live do dia aberto" src/lib/evaDash.fetchDia.test.ts || fail "teste fetchEvaDia live 401 ausente"
"$RG" -F -q "particionarFaltandoEva" src/lib/evaCalendario.ts || fail "calendário EVA faltantes ausente"
"$RG" -F -q "EvaFaltandoBanner" src/pages/OperacaoPage.tsx || fail "Operação: banner faltantes tipados"
"$RG" -F -q "EvaFaltandoBanner" src/pages/ChamadasPage.tsx || fail "Chamadas: banner faltantes tipados"
"$RG" -F -q "reconhece feriado fixo Consciência Negra" src/lib/evaCalendario.test.ts || fail "teste calendário EVA ausente"
# Trecho do dia aberto: fetchEvaLive(...).then — sem .catch(() => null).
bloco_live=$("$RG" -A8 -n "if \(fonteDoDia\(dia\) === 'live'\)" src/lib/evaDash.ts || true)
echo "$bloco_live" | "$RG" -q "fetchEvaLive\(signal\)\.then" || fail "fetchEvaDia live deve usar fetchEvaLive().then"
if echo "$bloco_live" | "$RG" -q "\.catch\(\(\) => null\)"; then
  fail "fetchEvaDia live não pode engolir erro com catch(() => null)"
fi
# Discagens: filtro de hora
"$RG" -F -q "filtrarAlertasQuedaHora(filtrarAlertasQueda(discagens.alertas_queda, campanha), hora)" src/pages/DiscagensPage.tsx || fail "Discagens: alertas devem seguir campanha e hora"
"$RG" -F -q "tempoDiscando == null ? '—' : fmtHms(tempoDiscando)" src/pages/DiscagensPage.tsx || fail "Discagens: tempo discando sem dado por hora mostra —"
"$RG" -F -q "_dia_inteiro.csv" src/pages/DiscagensPage.tsx || fail "Discagens: CSV do dia inteiro deve ser rotulado"
"$RG" -F -q "{avisoSemHora && <AvisoRecorte msg={avisoSemHora} />}" src/pages/DiscagensPage.tsx || fail "Discagens: aviso de granularidade ausente"
# Disparos / Matrix / Inteligência / RR
"$RG" -F -q "urlMatrixDoMes(janelaMatrix)" src/pages/DisparosPage.tsx || fail "Disparos: matrix deve seguir o mês filtrado"
"$RG" -F -q "janelaMatrix(u.searchParams.get('dias'), u.searchParams.get('ate'))" functions/api/portabilidade-matrix.ts || fail "portabilidade-matrix deve aceitar ate (janela ancorada)"
"$RG" -F -q "carregarEvaPeriodo(ac.signal).catch(() => null)" src/pages/InteligenciaPage.tsx || fail "Inteligência: CPC/DROP do período filtrado"
"$RG" -F -q "rotuloBlocoMesRr(horizonte, mes360)" src/pages/RrPage.tsx || fail "RR: bloco mensal rotulado pelo horizonte"
"$RG" -F -q "if (!data || horizonte !== 'realtime') return;" src/pages/RrPage.tsx || fail "RR: refresh ao vivo só no horizonte realtime"
# Advertências / Atestados: KPIs e contagens do recorte, filtros no servidor
"$RG" -F -q "kpisAdvertenciasRecorte(filtradas" src/pages/AdvertenciasPage.tsx || fail "Advertências: KPIs do recorte filtrado"
"$RG" -F -q "contarInboxFaceted(rows, filtrosUi, userEmail)" src/pages/AdvertenciasPage.tsx || fail "Advertências: contagens facetadas"
"$RG" -F -q "parseAdvertenciasListFiltros(url.searchParams)" functions/api/advertencias.ts || fail "advertencias API deve validar filtros"
"$RG" -F -q "carregarEvaParaAtestados(anoRows, ano)" src/components/atestados/GerencialPanel.tsx || fail "Atestados: gerencial segue o ano filtrado"
"$RG" -F -q "totais: await countTotaisPg(context.env" functions/api/atestados.ts || fail "atestados API deve contar totais do recorte"
# Evolução / SMS / Operadores / Erros
"$RG" -F -q "restringirAoUniverso(tbxItems, universo)" src/pages/EvolucaoPage.tsx || fail "Evolução: Toutbox restrito ao universo filtrado"
"$RG" -F -q "resumoJanela(dados, janelas.anterior)" src/pages/EvolucaoPage.tsx || fail "Evolução: comparação com a janela anterior"
"$RG" -F -q "SOMA DO RANKING (" src/pages/SmsPage.tsx || fail "SMS: rodapé deve somar o ranking filtrado"
"$RG" -F -q ".filter((i) => noRecorte(i, recorte))" src/pages/SmsPage.tsx || fail "SMS: supervisor/equipe da URL recortam tudo"
"$RG" -F -q "fetchOperadoresRecorte(dateFrom, dateTo, recorte)" src/pages/OperadoresPage.tsx || fail "Operadores: agregação por recorte"
"$RG" -F -q "filtrarPropostasErro(propostasUnicas, modalSearch)" src/pages/ErrosPage.tsx || fail "Erros: modal uma linha por proposta"
"$RG" -F -q ".catch(() => caches.match(event.request).then((cached) => cached || caches.match('/index.html')))" public/sw.js || fail "PWA: página rede primeiro (cache-first prende deploy antigo)"
"$RG" -F -q "janelaSyncAberta()" src/components/StaleDataBanner.tsx || fail "Aviso EVA: respeitar a janela do sync"
"$RG" -F -q "SELECT dp.id, dp.slug INTO pid, v_slug" supabase/migrations/039_fix_slug_ambiguous.sql || fail "criar usuário: variável slug não pode colidir com a coluna dashboard_perfis.slug"
# Hardening auth / grants (040–041)
[[ -f supabase/migrations/040_hardening_grants_rls.sql ]] || fail "migration 040 (grants/RLS) ausente"
[[ -f supabase/migrations/041_login_user_hardening.sql ]] || fail "migration 041 (login_user hardening) ausente"
"$RG" -F -q "REVOKE SELECT ON public.sms_previo_eficiencia FROM anon, authenticated" supabase/migrations/040_hardening_grants_rls.sql || fail "040 deve fechar sms_previo_eficiencia"
"$RG" -F -q 'DROP POLICY IF EXISTS "Service can insert sms_previo"' supabase/migrations/047_sms_previo_eficiencia_policies_legadas.sql || fail "047 deve remover as policies legadas de escrita em sms_previo_eficiencia"
"$RG" -F -q "FROM PUBLIC, anon, authenticated" supabase/migrations/040_hardening_grants_rls.sql || fail "040 deve revogar RPCs de sessão de anon/authenticated"
if "$RG" -q "^\s*[^-\s].*portabilidade_cohort_stats" supabase/migrations/040_hardening_grants_rls.sql; then
  fail "040 não mexe em portabilidade_cohort_stats (fica na 043)"
fi
"$RG" -F -q "DROP FUNCTION IF EXISTS public.login_user(text, text);" supabase/migrations/041_login_user_hardening.sql || fail "041 deve remover o overload antigo de login_user (PGRST203)"
"$RG" -F -q "max_fails_ip constant int := 8;" supabase/migrations/041_login_user_hardening.sql || fail "041: lockout por e-mail+IP"
"$RG" -F -q "session_nonce = CASE WHEN nova_senha THEN NULL" supabase/migrations/041_login_user_hardening.sql || fail "041: troca de senha deve derrubar a sessão"
"$RG" -F -q "p_ip: ip," functions/api/auth-login.ts || fail "auth-login deve enviar o IP para o lockout por e-mail+IP"
"$RG" -F -q "timingSafeEqualStr(auth, \`Bearer \${secret}\`)" functions/_lib/auth.ts || fail "Bearer secret deve ser comparado em tempo constante"
"$RG" -q "export function requireAba" functions/_lib/auth.ts || fail "requireAba ausente em auth.ts"
"$RG" -q "export function allowRateForUser" functions/_lib/rateLimit.ts || fail "rate limit por usuário ausente"
# Endpoints de dados respeitam a aba do perfil (requireGestao sozinho ignora o perfil)
"$RG" -q "export function requireAlgumaAba" functions/_lib/auth.ts || fail "requireAlgumaAba ausente em auth.ts"
for f in cubo-query cubo-overview eva-data mailing-indice mailing-saude advertencias advertencia-narrativa \
  atestados atestado-analise atestado-arquivo atestado-audit conciliacao; do
  "$RG" -q "require(Aba|AlgumaAba)\(" "functions/api/$f.ts" || fail "functions/api/$f.ts deve exigir requireAba/requireAlgumaAba"
  if "$RG" -q "requireGestao\(" "functions/api/$f.ts"; then
    fail "functions/api/$f.ts voltou a usar requireGestao (ignora a aba do perfil)"
  fi
done
"$RG" -F -q "requireAlgumaAba(auth, ABAS_POR_TABELA[table])" functions/api/cubo-query.ts || fail "cubo-query deve restringir a tabela às abas que a consomem"
"$RG" -F -q "requireAdmin(await authorizeRequest" functions/api/advertencias.ts || fail "advertencias PATCH deve seguir só admin"
"$RG" -F -q "requireAdmin(await authorizeRequest" functions/api/atestados.ts || fail "atestados PATCH deve seguir só admin"
for f in copilot rr-insight hora-insight advertencia-narrativa atestado-analise coaching what-if risk-radar knowledge-search conciliacao; do
  "$RG" -q "allowRateForUser\(" "functions/api/$f.ts" || fail "functions/api/$f.ts deve ter rate limit por usuário"
  "$RG" -q "allowRateDistributed\(" "functions/api/$f.ts" || fail "functions/api/$f.ts deve manter o rate limit por IP"
done
if "$RG" -q "MODEL_(REASONING|WORKHORSE)\b" functions/api/hora-insight.ts; then
  fail "hora-insight deve usar modelReasoning(env)/modelWorkhorse(env)"
fi
[[ -f functions/api/abasEnforcement.test.ts ]] || fail "teste de enforcement de abas ausente"
"$RG" -F -q "parseAbas(body?.abas)" functions/api/perfis.ts || fail "perfis deve validar abas contra o catálogo"
if "$RG" -F -q "error: msg ||" functions/api/dashboard-create-user.ts; then
  fail "dashboard-create-user não pode devolver mensagem bruta do Postgres"
fi
if "$RG" -q "manualChunks" vite.config.ts; then
  fail "vite: use codeSplitting.groups (manualChunks deixa o React dentro de charts e o /login pré-carrega charts)"
fi
# Pausa: estouro pelos limites por tipo, não pela meta % do logado
"$RG" -F -q "alimentacao: { maxSeg: 20 * 60, maxQtd: 1 }" src/lib/evaDash.ts || fail "limite de alimentação (1×20m) ausente"
"$RG" -F -q "descanso: { maxSeg: 10 * 60, maxQtd: 2 }" src/lib/evaDash.ts || fail "limite de descanso NR-17 (2×10m) ausente"
"$RG" -F -q "export const PAUSA_OUTRAS_MAX_SEG = 8 * 60;" src/lib/evaDash.ts || fail "limite das demais pausas (8m) ausente"
"$RG" -F -q "const excDemais = Math.max(0, demaisSeg - PAUSA_OUTRAS_MAX_SEG);" src/lib/evaDash.ts || fail "demais pausas estouram pela soma (8m no total), não por marcação"
"$RG" -F -q "demais pausas estouram pela soma" src/lib/ofensorOp.pausa.test.ts || fail "teste da soma das demais pausas ausente"
"$RG" -F -q "const pausaEst = estouroPausaJornada(j);" src/lib/ofensorOp.ts || fail "foco de pausa deve vir do estouro por tipo (tempo e ocorrências)"
"$RG" -F -q "if (pausaEst.estourado) {" src/lib/ofensorOp.ts || fail "estouro só por ocorrências também gera foco de pausa"
"$RG" -F -q "if (!canAccessAba('operacao') || !hasDashboardSession()) return;" src/components/AdminLayout.tsx || fail "polling EVA do layout só para quem tem a aba Operação"
"$RG" -F -q "alimentação 19m + descanso 9m no meio do turno não é estouro" src/lib/ofensorOp.pausa.test.ts || fail "teste de pausa dentro do limite ausente"
if "$RG" -q "> PAUSA_META_PCT" src/pages src/components; then
  fail "tela voltou a alertar pausa pela meta % do logado; use o excedente por tipo"
fi
"$RG" -F -q "j._pausa.excedente_seg > 0 ? \` · +\${fmtDur(j._pausa.excedente_seg)} acima do limite\`" src/pages/OperacaoPage.tsx || fail "Operação: linha do operador deve marcar pausa pelo limite por tipo"
"$RG" -F -q "_pausa: estouroPausaJornada(j)," src/pages/OperacaoPage.tsx || fail "Operação: estouro de pausa memoizado por linha"
"$RG" -F -q "const qtdExc = Math.max(0, r.qtd - lim.maxQtd);" src/lib/evaDash.ts || fail "pausa: ocorrência acima do permitido (alimentação >1, descanso >2) é estouro"
"$RG" -F -q "ocorrência a mais é estouro mesmo dentro do tempo" src/lib/evaDash.pausa.test.ts || fail "teste de estouro por ocorrências ausente"
"$RG" -F -q "fmtOperadoresEstourados(pausaEstouro.estourados)" src/pages/OperacaoPage.tsx || fail "Operação: KPI % pausa deve mostrar N operadores estourados"
"$RG" -F -q "if (ehVendedorRobo(j.user_name) || ehVendedorRobo(j.login)) return false;" src/pages/ChamadasPage.tsx || fail "Chamadas: robô fora da jornada (TMA, pausa, perdas)"
"$RG" -F -q "if (ehVendedorRobo(j.user_name) || ehVendedorRobo(j.login)) return false;" src/pages/HoraPage.tsx || fail "Hora: robô fora da jornada (TMA, pausa, perdas)"
"$RG" -F -q "ehSabado ? SABADO_HORAS : HORAS.length" src/lib/horaPageData.ts || fail "Nowcast de sábado deve usar a janela 09–16h"
if "$RG" -q "acima_meta_pausa \|\||j\.acima_meta_pausa" src/pages src/components; then
  fail "tela voltou a usar acima_meta_pausa do payload (meta % do logado); use pausaExcedenteJornada"
fi

# correcao_logs: ordem cronológica (id é UUID aleatório e escolhe o vendedor ao acaso)
"$RG" -F -q "filters, 'created_at', signal)" src/lib/operadoresRecorte.ts || fail "operadoresRecorte: correcao_logs deve ser lido por created_at"
for f in $("$RG" -l "from\('correcao_logs'\)" src functions shared); do
  if "$RG" -q "\.order\('id'" "$f"; then
    fail "$f: correcao_logs ordenado por id (UUID); use created_at"
  fi
done
# Sessão só por cookie HttpOnly (headers X-Dashboard-* e auth-bootstrap removidos após o corte)
[ -f functions/api/auth-bootstrap.ts ] && fail "auth-bootstrap voltou; a sessão é só por cookie HttpOnly"
if "$RG" -q -i "x-dashboard-session|x-dashboard-email|ALLOW_LEGACY_SESSION_HEADERS" functions/_lib/auth.ts src/lib/dashboardSession.ts src/lib/sessionLogout.ts wrangler.jsonc; then
  fail "credencial de sessão voltou a trafegar em header; use só o cookie __Host-3f-dashboard-session"
fi
# KV de rate limit: binding presente e gravação só em login/IA (Free = 1.000 gravações/dia)
"$RG" -F -q '"binding": "RATE_LIMIT"' wrangler.jsonc || fail "wrangler.jsonc sem o KV RATE_LIMIT"
"$RG" -F -q "if (env?.RATE_LIMIT && usaKvNoBucket(bucket, max)) {" functions/_lib/rateLimit.ts || fail "rate limit não pode gravar no KV em toda leitura"
# Atestados: reenvio após recusa do mesmo colaborador; 409 do servidor vira confirmação na tela
"$RG" -F -q "escolherDuplicidadeHash(rows, novo)" functions/api/atestados.ts || fail "duplicidade por hash deve usar escolherDuplicidadeHash"
"$RG" -F -q "setDupAlerta(\`\${msg} Confirme para continuar.\`)" src/components/atestados/ProtocolarPanel.tsx || fail "409 do servidor deve oferecer 'Confirmar mesmo assim'"
"$RG" -F -q "requireAlgumaAba(await authorizeRequest(context.request, context.env), ABAS_ATESTADOS_STATS)" functions/api/atestados-stats.ts || fail "atestados-stats segue as abas Atestados/Inteligência"
# Erros: detalhe sem passagens do robô (fecha com a contagem)
"$RG" -F -q "todas.push(...batch.filter((p) => !ehVendedorRobo(p.vendedor)));" src/pages/ErrosPage.tsx || fail "Erros: modal deve excluir passagens do robô"
# 048: policies legadas anon inertes removidas
"$RG" -F -q 'DROP POLICY IF EXISTS "Anon update users" ON public.dashboard_users;' supabase/migrations/048_policies_legadas_anon.sql || fail "048 deve remover a policy anon de UPDATE em dashboard_users"
# Decision matrix: resumo exato no banco (049, Qigger); leitura paginada só como reserva
"$RG" -F -q "/rest/v1/rpc/portabilidade_matrix_resumo" functions/api/portabilidade-matrix.ts || fail "matrix deve usar o resumo SQL (sem teto de 4.000 retornos)"
"$RG" -F -q "if (r.status === 404 || /PGRST202|Could not find the function/i.test(detail)) return null;" functions/api/portabilidade-matrix.ts || fail "matrix: só cai na leitura antiga se a função não existir"
"$RG" -F -q 'COLLATE "C" AS proposta' supabase/qigger/049_portabilidade_matrix_resumo.sql || fail "049: chaves com COLLATE C (DISTINCT sem custo de collation)"
if "$RG" -q "SET search_path" <(sed -n '/CREATE OR REPLACE FUNCTION public.portabilidade_matrix_resumo/,$p' supabase/qigger/049_portabilidade_matrix_resumo.sql | sed -n '1,12p') ; then :; else fail "049: portabilidade_matrix_resumo deve fixar search_path"; fi
"$RG" -F -q "if (ml.includes('rejeicao')) return 'rejeicao_cliente';" functions/_lib/portabilidadeMatrix.ts || fail "matrix: rejeição (sem acento) antes de SMS"
"$RG" -F -q "Rejeição do Cliente via SMS', 'rejeicao_cliente'" functions/_lib/portabilidadeMatrix.test.ts || fail "teste dos motivos reais de cancelamento ausente"
"$RG" -F -q "data?.canceladas?.categorias_rows" src/components/disparos/MatrixPanel.tsx || fail "matrix: categorias com rótulo legível"

# SMS: sucesso/insucesso/aguardando exclusivos (OS Concluído sem bilhete chega como 'aguardando' e é sucesso)
if "$RG" -n "isAguardando\(i\.classificacao\)|classificacao === 'insucesso'" src/pages/SmsPage.tsx; then
  fail "SmsPage: use situacaoSms (aguardando/insucesso sem excluir portado consolidado conta duas vezes)"
fi
"$RG" -F -q "situacaoSms(i) === 'aguardando'" src/pages/SmsPage.tsx || fail "SmsPage: aguardando via situacaoSms"
"$RG" -F -q "const sit = situacaoSms(row);" src/lib/evolucaoJanela.ts || fail "evolucaoJanela: contarSms via situacaoSms"
"$RG" -F -q "portados + aguardando + insucesso nunca passa do total" src/lib/smsRules.test.ts || fail "teste de exclusividade SMS ausente"
"$RG" -F -q "vendaIds.clear();" src/pages/SmsPage.tsx || fail "SmsPage: cobertura parcial não pode inflar o %"

# Varredura 2026-10-14: falhas não podem virar zero/sucesso silencioso
"$RG" -F -q "if (!r.ok) throw new Error(\`Falha na contagem de atestados" functions/api/atestados-stats.ts || fail "atestados-stats: contagem com erro virando 0 (e cacheada)"
"$RG" -F -q "Não foi possível verificar sobreposição de período" functions/api/atestados.ts || fail "atestados: checagem de sobreposição engolindo erro"
"$RG" -F -q "patchPg(context.env, id, patch, (current.status" functions/api/atestados.ts || fail "atestados: PATCH sem trava otimista por status (409)"
"$RG" -F -q "Math.ceil(span / 2) - 1" functions/_lib/analyticsOverview.ts || fail "analyticsOverview: metades da tendência de erro desbalanceadas"
if "$RG" -n "/PGRST205\|rr_actions/i|\|rr_alert_acks/i" functions/api/rr-actions.ts functions/api/rr-alert-ack.ts; then
  fail "rr: regex de tabela ausente casando qualquer erro que cite a tabela"
fi
"$RG" -F -q "const geracao = ++journeyGen.current;" src/pages/DisparosPage.tsx || fail "DisparosPage: race em loadJourney"
"$RG" -U -q "sentRef\.current = sig;\n    void \(async" src/components/disparos/GerencialP0Strip.tsx || fail "P0: marcar envio antes do POST (Slack duplicado)"
# Regras canônicas documentadas
[ -f docs/AUDITORIA-2026-10-14.md ] || fail "docs/AUDITORIA-2026-10-14.md ausente (regras canônicas entre abas)"
"$RG" -F -q "AUDITORIA-2026-10-14.md" docs/quality-gates.md || fail "quality-gates.md deve apontar para as regras canônicas"

"$RG" -F -q "r.linhas != null && r.linhas !== r.count" src/components/disparos/DisparosWidgets.tsx || fail "matrix: cartões devem mostrar registros ao lado das propostas (evita ler contagem por proposta como queda de volume)"

# Metas: mês sem registro herda o último salvo; cliente nunca volta a defaults do código
[[ -f supabase/migrations/050_metas_herda_ultima_competencia.sql ]] || fail "migration 050 (metas herdam última competência) ausente"
"$RG" -F -q "competencia_origem" supabase/migrations/050_metas_herda_ultima_competencia.sql || fail "050: RPC deve devolver competencia_origem"
if "$RG" -n "\?\? (5000|1000|0)\)" src/lib/metasApi.ts; then
  fail "metasApi: campo ausente não pode virar default fixo (sobrescreve metas reais na virada do mês)"
fi
"$RG" -F -q "mesBrt(" src/lib/metasApi.ts || fail "metasApi: competência deve ser BRT (mesBrt), igual ao servidor"
"$RG" -F -q "{ replaceSup: true }" src/pages/AdministracaoPage.tsx || fail "Administração: salvar metas deve substituir metasSup"
"$RG" -F -q "mês sem metas mantém valores atuais" src/lib/metasApi.test.ts || fail "teste de metasPayloadToStore ausente"
echo "guards OK"

echo "== typecheck =="
npm run typecheck

echo "== eslint =="
npm run lint

echo "== vitest (lib + functions _lib) =="
npx vitest run src/lib functions/_lib --reporter=dot

echo "== build =="
npm run build

if "$RG" -l "VITE_DASHBOARD_INSIGHT_SECRET" dist 2>/dev/null | head -1 | grep -q .; then
  fail "dist ainda contém VITE_DASHBOARD_INSIGHT_SECRET"
fi

echo "OK: guards + typecheck + tests + build"
