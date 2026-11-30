import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import type { AuthResult } from '../_lib/auth';

const authAtual = vi.hoisted(() => ({ value: { ok: true, mode: 'secret' } as AuthResult }));

vi.mock('../_lib/auth', async (importOriginal) => ({
  ...(await importOriginal<typeof import('../_lib/auth')>()),
  authorizeRequest: vi.fn(async () => authAtual.value),
}));
vi.mock('../_lib/rateLimit', async (importOriginal) => ({
  ...(await importOriginal<typeof import('../_lib/rateLimit')>()),
  allowRateDistributed: vi.fn(async () => true),
}));

import * as scoreTim from './score-tim';
import { resetOfficeEgressCacheForTests } from './score-tim';

const env = {
  SUPABASE_URL: 'https://sb.test',
  SUPABASE_SERVICE_KEY: 'service-key',
  SCORE_TIM_BASE_URL: 'http://bot.test:8000',
  SCORE_TIM_API_KEY: 'bot-key',
};

const validBody = {
  cpf: '52998224725',
  nome: 'Fulano da Silva',
  data_nascimento: '15/03/1990',
  nome_mae: 'Maria da Silva',
  uf: 'SP',
  telefone: '11987654321',
};

function ctx(
  method: string,
  path: string,
  body?: unknown,
  opts?: { ip?: string; env?: typeof env & { SCORE_TIM_ALLOWED_IPS?: string } },
) {
  const headers: Record<string, string> = { 'Content-Type': 'application/json' };
  if (opts?.ip) headers['cf-connecting-ip'] = opts.ip;
  return {
    env: opts?.env ?? env,
    request: new Request(`https://dash.test${path}`, {
      method,
      headers,
      body: body === undefined ? undefined : JSON.stringify(body),
    }),
  };
}

describe('score-tim BFF', () => {
  beforeEach(() => {
    resetOfficeEgressCacheForTests();
    authAtual.value = { ok: true, mode: 'secret' };
    vi.stubGlobal(
      'fetch',
      vi.fn(async (url: string, init?: RequestInit) => {
        if (String(url).endsWith('/queries') && init?.method === 'POST') {
          return new Response(
            JSON.stringify({
              query_id: 'qid-1',
              queue_depth: 2,
              queue_ahead: 1,
              queue_position: 2,
            }),
            { status: 202 },
          );
        }
        if (String(url).includes('/queries/qid-1')) {
          return new Response(
            JSON.stringify({
              query_id: 'qid-1',
              status: 'APPROVED',
              score: 70,
              outcome_code: 'SCORE_APROVADO',
              plans: [{ nome: 'Nao deve vazar' }],
              eta_hint_seconds: 55,
            }),
            { status: 200 },
          );
        }
        if (String(url).includes('/lookup')) {
          return new Response(JSON.stringify({ found: true, nome: 'Fulano' }), {
            status: 200,
          });
        }
        if (String(url).endsWith('/queue')) {
          return new Response(
            JSON.stringify({
              status: 'ok',
              queue_depth: 3,
              pending: 2,
              processing: 1,
              queue_max: 100,
            }),
            { status: 200 },
          );
        }
        return new Response('nope', { status: 404 });
      }),
    );
  });

  afterEach(() => {
    vi.unstubAllGlobals();
    vi.clearAllMocks();
  });

  it('POST enfileira e devolve query_id (202)', async () => {
    const res = await scoreTim.onRequestPost(
      ctx('POST', '/api/score-tim', validBody) as never,
    );
    expect(res.status).toBe(202);
    const body = (await res.json()) as {
      query_id?: string;
      cpf_masked?: string;
      queue_depth?: number;
      queue_ahead?: number;
    };
    expect(body.query_id).toBe('qid-1');
    expect(body.cpf_masked).toMatch(/\*\*\*/);
    expect(body.queue_depth).toBe(2);
    expect(body.queue_ahead).toBe(1);
  });

  it('POST 422 sem celular válido', async () => {
    // Fora de SP (11) ainda exige 11 dígitos com nono dígito.
    const res = await scoreTim.onRequestPost(
      ctx('POST', '/api/score-tim', { ...validBody, telefone: '2133334444' }) as never,
    );
    expect(res.status).toBe(422);
  });

  it('POST aceita SP (11) com 10 dígitos (nono opcional)', async () => {
    const res = await scoreTim.onRequestPost(
      ctx('POST', '/api/score-tim', { ...validBody, telefone: '1133334444' }) as never,
    );
    expect(res.status).toBe(202);
  });

  it('POST aceita SP (11) com 11 dígitos sem nono dígito', async () => {
    const res = await scoreTim.onRequestPost(
      ctx('POST', '/api/score-tim', { ...validBody, telefone: '11639207465' }) as never,
    );
    expect(res.status).toBe(202);
  });

  it('POST 422 CPF curto (não faz padStart)', async () => {
    const res = await scoreTim.onRequestPost(
      ctx('POST', '/api/score-tim', { ...validBody, cpf: '123' }) as never,
    );
    expect(res.status).toBe(422);
    const fetchMock = vi.mocked(fetch);
    expect(fetchMock).not.toHaveBeenCalled();
  });

  it('POST 422 data de nascimento inválida', async () => {
    const res = await scoreTim.onRequestPost(
      ctx('POST', '/api/score-tim', { ...validBody, data_nascimento: '31/02/1990' }) as never,
    );
    expect(res.status).toBe(422);
  });

  it('POST deriva UF do DDD (RN)', async () => {
    const fetchMock = vi.mocked(fetch);
    const res = await scoreTim.onRequestPost(
      ctx('POST', '/api/score-tim', {
        ...validBody,
        uf: 'SP',
        telefone: '84999887766',
      }) as never,
    );
    expect(res.status).toBe(202);
    const call = fetchMock.mock.calls.find((c) => String(c[0]).endsWith('/queries'));
    const sent = JSON.parse(String(call?.[1]?.body || '{}')) as {
      uf?: string;
      cep?: string;
      data_nascimento?: string;
    };
    expect(sent.uf).toBe('RN');
    expect(sent.cep).toBe('');
    expect(sent.data_nascimento).toBe('15/03/1990');
  });

  it('GET status devolve APPROVED sem planos e com ETA', async () => {
    const res = await scoreTim.onRequestGet(
      ctx('GET', '/api/score-tim?query_id=qid-1') as never,
    );
    expect(res.status).toBe(200);
    const body = (await res.json()) as {
      status?: string;
      score?: number;
      plans?: unknown;
      eta_hint_seconds?: number;
    };
    expect(body.status).toBe('APPROVED');
    expect(body.score).toBe(70);
    expect(body.plans).toBeUndefined();
    expect(body.eta_hint_seconds).toBe(55);
  });

  it('GET queue=1 devolve snapshot da fila', async () => {
    const res = await scoreTim.onRequestGet(
      ctx('GET', '/api/score-tim?queue=1') as never,
    );
    expect(res.status).toBe(200);
    const body = (await res.json()) as {
      queue_depth?: number;
      pending?: number;
      processing?: number;
    };
    expect(body.queue_depth).toBe(3);
    expect(body.pending).toBe(2);
    expect(body.processing).toBe(1);
  });

  it('GET status 404 devolve NOT_FOUND sem inventar PROCESSING', async () => {
    const res = await scoreTim.onRequestGet(
      ctx('GET', '/api/score-tim?query_id=desconhecido') as never,
    );
    expect(res.status).toBe(404);
    const body = (await res.json()) as {
      status?: string;
      queue_ahead?: number | null;
      queue_depth?: number;
    };
    expect(body.status).toBe('NOT_FOUND');
    expect(body.queue_ahead).toBeNull();
    expect(body.queue_depth).toBe(3);
  });

  it('GET lookup devolve found', async () => {
    const res = await scoreTim.onRequestGet(
      ctx('GET', '/api/score-tim?lookup=1&cpf=52998224725') as never,
    );
    expect(res.status).toBe(200);
    const body = (await res.json()) as { found?: boolean };
    expect(body.found).toBe(true);
  });

  it('GET 422 query_id com caracteres inválidos', async () => {
    const res = await scoreTim.onRequestGet(
      ctx('GET', '/api/score-tim?query_id=../etc/passwd') as never,
    );
    expect(res.status).toBe(422);
  });

  it('403 para sessão sem acesso à aba', async () => {
    authAtual.value = {
      ok: true,
      mode: 'session',
      user: { id: '1', email: 'v@t.com', role: 'viewer', abas: ['dashboard'] },
    };
    const res = await scoreTim.onRequestPost(
      ctx('POST', '/api/score-tim', validBody) as never,
    );
    expect(res.status).toBe(403);
  });

  it('503 sem SCORE_TIM_BASE_URL', async () => {
    const res = await scoreTim.onRequestPost({
      env: { ...env, SCORE_TIM_BASE_URL: '' },
      request: ctx('POST', '/api/score-tim', validBody).request,
    } as never);
    expect(res.status).toBe(503);
  });

  it('503 sem SCORE_TIM_API_KEY', async () => {
    const res = await scoreTim.onRequestPost({
      env: { ...env, SCORE_TIM_API_KEY: '' },
      request: ctx('POST', '/api/score-tim', validBody).request,
    } as never);
    expect(res.status).toBe(503);
  });

  it('403 fora do IP do escritório quando SCORE_TIM_ALLOWED_IPS está setado', async () => {
    const res = await scoreTim.onRequestPost(
      ctx('POST', '/api/score-tim', validBody, {
        ip: '8.8.8.8',
        env: { ...env, SCORE_TIM_ALLOWED_IPS: '177.36.223.54' },
      }) as never,
    );
    expect(res.status).toBe(403);
    const body = (await res.json()) as { code?: string };
    expect(body.code).toBe('OFFICE_NETWORK_REQUIRED');
    const fetchMock = vi.mocked(fetch);
    expect(fetchMock).toHaveBeenCalled();
    expect(
      fetchMock.mock.calls.some((c) =>
        String(c[0]).includes('/rest/v1/consulta_tim_access_audit'),
      ),
    ).toBe(true);
    expect(
      fetchMock.mock.calls.every((c) => !String(c[0]).includes('/queries')),
    ).toBe(true);
  });

  it('admin@3fcontact.com dispensa trava de IP; demais usuários seguem allowlist', async () => {
    authAtual.value = {
      ok: true,
      mode: 'session',
      user: {
        id: 'admin-1',
        email: 'admin@3fcontact.com',
        role: 'admin',
        abas: ['consulta-tim'],
      },
    };
    const adminOk = await scoreTim.onRequestPost(
      ctx('POST', '/api/score-tim', validBody, {
        ip: '8.8.8.8',
        env: { ...env, SCORE_TIM_ALLOWED_IPS: '177.36.223.54' },
      }) as never,
    );
    expect(adminOk.status).toBe(202);

    authAtual.value = {
      ok: true,
      mode: 'session',
      user: {
        id: 'op-1',
        email: 'operador@3fcontact.com',
        role: 'viewer',
        abas: ['consulta-tim'],
      },
    };
    const opDenied = await scoreTim.onRequestPost(
      ctx('POST', '/api/score-tim', validBody, {
        ip: '8.8.8.8',
        env: { ...env, SCORE_TIM_ALLOWED_IPS: '177.36.223.54' },
      }) as never,
    );
    expect(opDenied.status).toBe(403);
  });

  it('IP medido pela VM substitui o secret antigo', async () => {
    const fetchMock = vi.mocked(fetch);
    fetchMock.mockImplementation(async (input, init) => {
      const target = String(input);
      if (target.endsWith('/office-egress')) {
        return new Response(JSON.stringify({ ip: '177.36.223.54', ok: true }), {
          status: 200,
        });
      }
      if (target.includes('/rest/v1/consulta_tim_access_audit')) {
        return new Response(null, { status: 201 });
      }
      if (target.endsWith('/queries') && init?.method === 'POST') {
        return new Response(JSON.stringify({ query_id: 'qid-live', queue_depth: 0 }), {
          status: 202,
        });
      }
      return new Response('nope', { status: 404 });
    });
    const stale = await scoreTim.onRequestPost(
      ctx('POST', '/api/score-tim', validBody, {
        ip: '177.36.223.50',
        env: { ...env, SCORE_TIM_ALLOWED_IPS: '177.36.223.50' },
      }) as never,
    );
    expect(stale.status).toBe(403);
    const current = await scoreTim.onRequestPost(
      ctx('POST', '/api/score-tim', validBody, {
        ip: '177.36.223.54',
        env: { ...env, SCORE_TIM_ALLOWED_IPS: '177.36.223.50' },
      }) as never,
    );
    expect(current.status).toBe(202);
  });

  it('dual-WAN: ips[] retidos liberam Mac e VM', async () => {
    resetOfficeEgressCacheForTests();
    const fetchMock = vi.mocked(fetch);
    fetchMock.mockImplementation(async (input, init) => {
      const target = String(input);
      if (target.endsWith('/office-egress')) {
        return new Response(
          JSON.stringify({
            ip: '177.36.223.54',
            ips: ['177.36.223.54', '200.5.34.35'],
            ok: true,
          }),
          { status: 200 },
        );
      }
      if (target.includes('/rest/v1/consulta_tim_access_audit')) {
        return new Response(null, { status: 201 });
      }
      if (target.endsWith('/queries') && init?.method === 'POST') {
        return new Response(JSON.stringify({ query_id: 'qid-dual', queue_depth: 0 }), {
          status: 202,
        });
      }
      return new Response('nope', { status: 404 });
    });
    const a = await scoreTim.onRequestPost(
      ctx('POST', '/api/score-tim', validBody, {
        ip: '200.5.34.35',
        env: { ...env, SCORE_TIM_ALLOWED_IPS: '1.2.3.4' },
      }) as never,
    );
    expect(a.status).toBe(202);
    const b = await scoreTim.onRequestPost(
      ctx('POST', '/api/score-tim', validBody, {
        ip: '177.36.223.54',
        env: { ...env, SCORE_TIM_ALLOWED_IPS: '1.2.3.4' },
      }) as never,
    );
    expect(b.status).toBe(202);
  });

  it('POST ok com IP do escritório na allowlist', async () => {
    const res = await scoreTim.onRequestPost(
      ctx('POST', '/api/score-tim', validBody, {
        ip: '177.36.223.54',
        env: { ...env, SCORE_TIM_ALLOWED_IPS: '177.36.223.54' },
      }) as never,
    );
    expect(res.status).toBe(202);
  });

  it('GET também exige a rede do escritório', async () => {
    const res = await scoreTim.onRequestGet(
      ctx('GET', '/api/score-tim?queue=1', undefined, {
        ip: '1.2.3.4',
        env: { ...env, SCORE_TIM_ALLOWED_IPS: '177.36.223.54' },
      }) as never,
    );
    expect(res.status).toBe(403);
  });

  it('GET notice_ack registra o aviso sem exigir a rede', async () => {
    const fetchMock = vi.mocked(fetch);
    fetchMock.mockImplementation(async (input) => {
      if (String(input).includes('/rest/v1/consulta_tim_access_audit')) {
        return new Response(null, { status: 201 });
      }
      return new Response('nope', { status: 404 });
    });
    const res = await scoreTim.onRequestGet(
      ctx('GET', '/api/score-tim?notice_ack=1', undefined, {
        ip: '8.8.8.8',
        env: { ...env, SCORE_TIM_ALLOWED_IPS: '177.36.223.54' },
      }) as never,
    );
    expect(res.status).toBe(200);
    const body = (await res.json()) as { ok?: boolean; event?: string };
    expect(body.ok).toBe(true);
    expect(body.event).toBe('office_network_notice_ack');
  });
});
