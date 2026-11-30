import { useEffect, useState, useCallback, useRef } from 'react';
import {
  BarChart3, CheckCircle2, AlertTriangle, TrendingUp,
  Users, Clock, Filter, Calendar, RefreshCw, PieChart, Lightbulb, MessageSquare, ArrowRight
} from 'lucide-react';
import { Link } from 'react-router-dom';
import { AdminLayout } from '../components/AdminLayout';
import { fetchCuboOverview } from '../lib/cuboOverview';
import type { CuboOverview } from '../../functions/_lib/cuboAggregates';
import { getDefaultDateRange } from '../lib/dateFilter';
import { usePeriodoCompartilhado } from '../store/filtroStore';
import { horaMinutoBrt } from '../lib/brt';
import { enviadosTbx, pctTbx } from '../lib/toutboxVisao';

interface DashboardStats {
  totalPropostas: number;
  totalCorrigidas: number;
  taxaErro: number;
  tempoMedio: number;
  topErro: string;
  supervisoresAtivos: number;
  tbxEntregue: number;
  tbxEmRota: number;
  tbxInsucesso: number;
  tbxSemRastreio: number;
  tbxPct: number;
  tbxConsultado: string | null;
}

interface SupervisorResumo {
  supervisor: string;
  equipe: string;
  total_propostas: number;
  total_corrigidas: number;
  taxa_erro_pct: number;
  tbx_entregue?: number;
  tbx_em_rota?: number;
  tbx_insucesso?: number;
}

function formatSupervisor(s: string | null): string {
  if (!s || s === '-' || s.trim() === '') return 'Não identificado';
  return s;
}

export function DashboardPage() {
  const [stats, setStats] = useState<DashboardStats | null>(null);
  const [supervisores, setSupervisores] = useState<SupervisorResumo[]>([]);
  const [ofensoresTbx, setOfensoresTbx] = useState<CuboOverview['toutbox_supervisores']>([]);
  const [isLoading, setIsLoading] = useState(true);
  const { dateFrom, dateTo, setDateFrom, setDateTo, setPeriodo } = usePeriodoCompartilhado(getDefaultDateRange);
  const [lastUpdate, setLastUpdate] = useState<Date>(new Date());
  const [isRefreshing, setIsRefreshing] = useState(false);
  const [error, setError] = useState('');
  const fetchReqRef = useRef(0);

  const fetchData = useCallback(async (showLoading = true) => {
    const req = ++fetchReqRef.current;
    if (showLoading) setIsLoading(true);
    setIsRefreshing(true);
    setError('');
    try {
      const overview = await fetchCuboOverview(dateFrom, dateTo);
      if (req !== fetchReqRef.current) return;
      setStats({
        totalPropostas: overview.dashboard.total_propostas,
        totalCorrigidas: overview.dashboard.total_corrigidas,
        taxaErro: overview.dashboard.taxa_erro_pct,
        tempoMedio: overview.dashboard.tempo_medio_ms,
        topErro: overview.dashboard.top_erro,
        supervisoresAtivos: overview.dashboard.supervisores_ativos,
        tbxEntregue: overview.dashboard.tbx_entregue || 0,
        tbxEmRota: overview.dashboard.tbx_em_rota || 0,
        tbxInsucesso: overview.dashboard.tbx_insucesso || 0,
        tbxSemRastreio: overview.dashboard.tbx_sem_rastreio || 0,
        tbxPct: overview.dashboard.tbx_pct_entregue || 0,
        tbxConsultado: overview.dashboard.tbx_consultado_em || null,
      });
      setSupervisores(overview.dashboard_supervisores);
      setOfensoresTbx(overview.toutbox_supervisores || []);
    } catch (err) {
      if (req !== fetchReqRef.current) return;
      console.error(err);
      setError(err instanceof Error ? err.message : 'Erro ao carregar dados');
    } finally {
      if (req === fetchReqRef.current) {
        setIsLoading(false);
        setIsRefreshing(false);
        setLastUpdate(new Date());
      }
    }
  }, [dateFrom, dateTo]);

  // Auto-refresh a cada 10 minutos
  useEffect(() => {
    fetchData();
    const interval = setInterval(() => {
      if (!document.hidden) fetchData(false);
    }, 10 * 60 * 1000);
    return () => clearInterval(interval);
  }, [fetchData]);

  const handleRefresh = () => fetchData(false);

  const shortcuts = [
    { to: '/erros', label: 'Estratificação de erros', description: 'Entenda os erros mais frequentes', icon: PieChart, color: 'text-red-600', bg: 'bg-red-50' },
    { to: '/operadores', label: 'Operadores', description: 'Acompanhe vendedores e vínculos', icon: Users, color: 'text-blue-600', bg: 'bg-blue-50' },
    { to: '/evolucao', label: 'Evolução', description: 'Compare qualidade ao longo do tempo', icon: TrendingUp, color: 'text-emerald-600', bg: 'bg-emerald-50' },
    { to: '/insights', label: 'Insights cadastrais', description: 'Veja padrões e reincidências', icon: Lightbulb, color: 'text-amber-600', bg: 'bg-amber-50' },
    { to: '/sms', label: 'SMS prévio', description: 'Consulte adesão e eficiência', icon: MessageSquare, color: 'text-purple-600', bg: 'bg-purple-50' },
  ];

  const metricCards = [
    { icon: BarChart3, label: 'Total propostas', value: stats?.totalPropostas ?? 0, format: (v: number) => v.toString(), color: 'text-blue-600', bg: 'bg-blue-50' },
    { icon: CheckCircle2, label: 'Sem erro', value: (stats?.totalPropostas ?? 0) - (stats?.totalCorrigidas ?? 0), format: (v: number) => v.toString(), color: 'text-emerald-600', bg: 'bg-emerald-50' },
    { icon: AlertTriangle, label: 'Com erro', value: stats?.totalCorrigidas ?? 0, format: (v: number) => v.toString(), color: 'text-amber-600', bg: 'bg-amber-50' },
    { icon: TrendingUp, label: 'Taxa de erro', value: stats?.taxaErro ?? 0, format: (v: number) => `${v.toFixed(1)}%`, color: 'text-red-500', bg: 'bg-red-50' },
    { icon: Clock, label: 'Tempo medio', value: stats?.tempoMedio ?? 0, format: (v: number) => `${(v / 1000).toFixed(1)}s`, color: 'text-purple-600', bg: 'bg-purple-50' },
    { icon: Users, label: 'Supervisores', value: stats?.supervisoresAtivos ?? 0, format: (v: number) => v.toString(), color: 'text-teal-600', bg: 'bg-teal-50' },
  ];

  return (
    <AdminLayout title="Dashboard" subtitle="Visao consolidada - Correção Cadastral">
      {/* Filters */}
      <div className="card p-4 shadow-sm mb-6">
        <div className="flex flex-col sm:flex-row items-start sm:items-center gap-3">
          <Filter size={14} className="text-gray-400 flex-shrink-0 hidden sm:block" />
          <div className="flex items-center gap-2 w-full sm:w-auto">
            <Calendar size={14} className="text-gray-400 flex-shrink-0" />
            <input
              type="date"
              value={dateFrom}
              onChange={(e) => setDateFrom(e.target.value)}
              className="input-field text-sm py-2 w-full sm:w-40"
              aria-label="Data inicial"
            />
            <span className="text-xs text-gray-400">ate</span>
            <input
              type="date"
              value={dateTo}
              onChange={(e) => setDateTo(e.target.value)}
              className="input-field text-sm py-2 w-full sm:w-40"
              aria-label="Data final"
            />
          </div>
          {(dateFrom || dateTo) && (
            <button
              onClick={() => setPeriodo(getDefaultDateRange())}
              className="text-xs text-blue-600 font-semibold hover:text-blue-700"
            >
              Limpar
            </button>
          )}

          {/* Refresh button */}
          <div className="ml-auto flex items-center gap-2">
            <span className="badge bg-emerald-50 text-emerald-600 hidden sm:inline-flex">
              Auto: 10min
            </span>
            <span className="text-xs text-gray-400 hidden sm:inline">
              {lastUpdate.toLocaleTimeString('pt-BR')}
            </span>
            <button
              onClick={handleRefresh}
              disabled={isRefreshing}
              className="btn-secondary flex items-center gap-1.5 text-xs py-2 px-3 disabled:opacity-50"
              title="Atualizar dados"
            >
              <RefreshCw size={14} className={isRefreshing ? 'animate-spin' : ''} />
              Atualizar
            </button>
          </div>
        </div>
      </div>

      {isLoading ? (
        <div className="grid grid-cols-1 sm:grid-cols-2 lg:grid-cols-3 gap-4">
          {[...Array(6)].map((_, i) => <div key={i} className="card p-6 h-28 skeleton" />)}
        </div>
      ) : error ? (
        <div className="card p-6 shadow-sm text-center">
          <AlertTriangle size={32} className="mx-auto mb-3 text-red-400" />
          <p className="text-sm text-red-600 font-medium">{error}</p>
          <button onClick={handleRefresh} className="btn-primary mt-4 text-sm">
            Tentar novamente
          </button>
        </div>
      ) : (
        <>
          {/* Metrics */}
          <div className="grid grid-cols-1 sm:grid-cols-2 lg:grid-cols-3 gap-4 mb-8">
            {metricCards.map((m, i) => (
              <div key={m.label} className="card p-6 shadow-sm hover-lift ring-highlight card-enter" style={{ animationDelay: `${i * 80}ms` }}>
                <div className="flex items-center justify-between mb-3">
                  <span className="text-sm font-medium text-gray-500">{m.label}</span>
                  <div className={`w-9 h-9 ${m.bg} rounded-xl flex items-center justify-center`}>
                    <m.icon size={18} className={m.color} />
                  </div>
                </div>
                <div className={`text-3xl font-black ${m.color}`}>
                  {m.format(m.value)}
                </div>
              </div>
            ))}
          </div>

          {(() => {
            const enviados = (stats?.tbxEntregue ?? 0) + (stats?.tbxEmRota ?? 0) + (stats?.tbxInsucesso ?? 0);
            const pctEnt = pctTbx(stats?.tbxEntregue ?? 0, enviados);
            const pctRota = pctTbx(stats?.tbxEmRota ?? 0, enviados);
            const pctIns = pctTbx(stats?.tbxInsucesso ?? 0, enviados);
            const ofensores = [...ofensoresTbx]
              .map((s) => {
                const base = enviadosTbx(s);
                return { ...s, enviados: base, pctIns: pctTbx(s.tbx_insucesso || 0, base) };
              })
              .filter((s) => s.enviados > 0)
              .sort((a, b) => b.pctIns - a.pctIns || (b.tbx_insucesso || 0) - (a.tbx_insucesso || 0));
            return (
              <section className="mb-8" aria-labelledby="toutbox-enviado">
                <div className="card shadow-sm overflow-hidden">
                  <div className="px-6 py-4 border-b border-gray-100">
                    <h2 id="toutbox-enviado" className="text-base font-bold text-gray-900">Enviado à Toutbox</h2>
                    <p className="text-xs text-gray-400 mt-0.5">
                      Vendas do período filtrado acima. Percentuais sobre o que saiu para entrega. eSIM e sem pacote ficam de fora. Ofensores ordenados pelo % de insucesso.
                    </p>
                  </div>
                  <div className="grid grid-cols-2 lg:grid-cols-5 gap-3 p-4">
                    <div className="rounded-xl bg-gray-50 p-4">
                      <p className="text-xs font-medium text-gray-500">Enviados</p>
                      <p className="text-3xl font-black text-gray-900">{enviados}</p>
                      <p className="text-[11px] text-gray-500">entregue + em rota + insucesso</p>
                    </div>
                    <div className="rounded-xl bg-teal-50 p-4">
                      <p className="text-xs font-medium text-teal-800">% entregue</p>
                      <p className="text-3xl font-black text-teal-700">{pctEnt.toFixed(1)}%</p>
                      <p className="text-[11px] text-teal-800">{stats?.tbxEntregue ?? 0}</p>
                    </div>
                    <div className="rounded-xl bg-indigo-50 p-4">
                      <p className="text-xs font-medium text-indigo-800">% em rota</p>
                      <p className="text-3xl font-black text-indigo-700">{pctRota.toFixed(1)}%</p>
                      <p className="text-[11px] text-indigo-800">{stats?.tbxEmRota ?? 0}</p>
                    </div>
                    <div className="rounded-xl bg-rose-50 p-4 ring-2 ring-rose-200">
                      <p className="text-xs font-semibold text-rose-800">% insucesso</p>
                      <p className="text-3xl font-black text-rose-700">{pctIns.toFixed(1)}%</p>
                      <p className="text-[11px] text-rose-800">{stats?.tbxInsucesso ?? 0} no fechamento</p>
                    </div>
                    <div className="rounded-xl bg-amber-50 p-4">
                      <p className="text-xs font-medium text-amber-800">Sem rastreio</p>
                      <p className="text-3xl font-black text-amber-700">{stats?.tbxSemRastreio ?? 0}</p>
                      <p className="text-[11px] text-amber-800">ainda sem pacote Toutbox</p>
                    </div>
                  </div>
                  {ofensores.length > 0 && (
                    <div className="overflow-x-auto border-t border-gray-100">
                      <table className="w-full text-sm">
                        <thead>
                          <tr className="text-gray-500 border-b border-gray-100">
                            <th className="text-left px-6 py-2 font-medium">Ofensor</th>
                            <th className="text-left px-4 py-2 font-medium">Equipe</th>
                            <th className="text-right px-4 py-2 font-medium">Enviados</th>
                            <th className="text-right px-4 py-2 font-medium">Insucesso</th>
                            <th className="text-right px-6 py-2 font-medium">% insucesso</th>
                          </tr>
                        </thead>
                        <tbody>
                          {ofensores.map((s) => (
                            <tr key={`${s.supervisor}-${s.equipe}`} className={s.pctIns > 0 ? 'bg-rose-50/60' : ''}>
                              <td className="px-6 py-2 font-semibold text-gray-900">{formatSupervisor(s.supervisor)}</td>
                              <td className="px-4 py-2 text-gray-600">{s.equipe || '—'}</td>
                              <td className="px-4 py-2 text-right">{s.enviados}</td>
                              <td className="px-4 py-2 text-right text-rose-700 font-semibold">{s.tbx_insucesso || 0}</td>
                              <td className="px-6 py-2 text-right">
                                <span className={`badge ${s.pctIns > 0 ? 'bg-rose-100 text-rose-700' : 'bg-gray-100 text-gray-500'}`}>
                                  {s.pctIns.toFixed(1)}%
                                </span>
                              </td>
                            </tr>
                          ))}
                        </tbody>
                      </table>
                    </div>
                  )}
                </div>
              </section>
            );
          })()}

          <section className="mb-8" aria-labelledby="dashboard-atalhos">
            <div className="flex items-center justify-between mb-3">
              <div>
                <h2 id="dashboard-atalhos" className="text-base font-bold text-gray-900">Atalhos de análise</h2>
                <p className="text-xs text-gray-400">Continue a investigação a partir do resumo</p>
              </div>
            </div>
            <div className="grid grid-cols-1 sm:grid-cols-2 xl:grid-cols-5 gap-3">
              {shortcuts.map((item) => (
                <Link key={item.to} to={item.to} className="card p-4 shadow-sm hover-lift group">
                  <div className={`w-9 h-9 ${item.bg} rounded-xl flex items-center justify-center mb-3`}>
                    <item.icon size={18} className={item.color} />
                  </div>
                  <p className="text-sm font-bold text-gray-900 flex items-center gap-1">
                    {item.label}
                    <ArrowRight size={13} className="opacity-0 -translate-x-1 group-hover:opacity-100 group-hover:translate-x-0 transition-all" />
                  </p>
                  <p className="text-xs text-gray-400 mt-1">{item.description}</p>
                </Link>
              ))}
            </div>
          </section>

          {/* Supervisor ranking table */}
          <div className="card shadow-sm">
            <div className="px-6 py-4 border-b border-gray-100">
              <h2 className="text-base font-bold text-gray-900">Ranking Supervisores</h2>
              <p className="text-xs text-gray-400 mt-0.5">
                Taxa de erro e propostas seguem o filtro acima. Enviados e os percentuais Toutbox também são das vendas desse período. eSIM e sem pacote ficam de fora.
                {stats?.tbxConsultado ? ` · atualizado ${horaMinutoBrt(stats.tbxConsultado)}` : ''}
              </p>
            </div>
            {supervisores.length === 0 ? (
              <div className="px-6 py-12 text-center text-gray-400">
                <Users size={32} className="mx-auto mb-3 opacity-40" />
                <p className="text-sm">Sem dados no periodo selecionado.</p>
              </div>
            ) : (
              <div className="overflow-x-auto">
                <table className="w-full text-sm">
                  <thead>
                    <tr className="border-b border-gray-100 text-gray-500">
                      <th className="text-left px-6 py-3 font-medium">#</th>
                      <th className="text-left px-6 py-3 font-medium">Supervisor</th>
                      <th className="text-left px-6 py-3 font-medium">Equipe</th>
                      <th className="text-right px-6 py-3 font-medium">Propostas</th>
                      <th className="text-right px-6 py-3 font-medium">Corrigidas</th>
                      <th className="text-right px-6 py-3 font-medium">Taxa Erro</th>
                      <th className="text-right px-4 py-3 font-medium">Enviados</th>
                      <th className="text-right px-4 py-3 font-medium">% entregue</th>
                      <th className="text-right px-4 py-3 font-medium">% rota</th>
                      <th className="text-right px-4 py-3 font-medium">% insucesso</th>
                    </tr>
                  </thead>
                  <tbody>
                    {supervisores.map((s, i) => (
                      <tr key={`${s.supervisor}-${s.equipe}`} className="border-b border-gray-50 hover:bg-blue-50/50 transition-all duration-200 fade-slide-up" style={{ animationDelay: `${i * 40 + 200}ms` }}>
                        <td className="px-6 py-3 font-bold text-gray-400">{i + 1}</td>
                        <td className="px-6 py-3 font-semibold text-gray-900">{formatSupervisor(s.supervisor)}</td>
                        <td className="px-6 py-3 text-gray-600">{s.equipe || '-'}</td>
                        <td className="px-6 py-3 text-right">{s.total_propostas}</td>
                        <td className="px-6 py-3 text-right text-amber-600 font-semibold">{s.total_corrigidas}</td>
                        <td className="px-6 py-3 text-right">
                          <span className={`badge ${
                            s.taxa_erro_pct < 50 ? 'bg-emerald-50 text-emerald-600'
                            : s.taxa_erro_pct < 75 ? 'bg-amber-50 text-amber-600'
                            : 'bg-red-50 text-red-600'
                          }`}>
                            {s.taxa_erro_pct.toFixed(1)}%
                          </span>
                        </td>
                        <td className="px-4 py-3 text-right">{enviadosTbx(s)}</td>
                        <td className="px-4 py-3 text-right text-teal-700">{pctTbx(s.tbx_entregue || 0, enviadosTbx(s)).toFixed(1)}%</td>
                        <td className="px-4 py-3 text-right text-indigo-700">{pctTbx(s.tbx_em_rota || 0, enviadosTbx(s)).toFixed(1)}%</td>
                        <td className="px-4 py-3 text-right font-semibold text-rose-700">{pctTbx(s.tbx_insucesso || 0, enviadosTbx(s)).toFixed(1)}%</td>
                      </tr>
                    ))}
                  </tbody>
                </table>
                <div className="px-6 py-3 border-t border-gray-100 text-xs text-gray-400">
                  {supervisores.length} supervisores · {supervisores.reduce((s, r) => s + r.total_propostas, 0)} propostas no total
                </div>
              </div>
            )}
          </div>
        </>
      )}
    </AdminLayout>
  );
}
