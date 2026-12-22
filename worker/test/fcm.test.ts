import { describe, expect, it, vi } from 'vitest';
import { buildFcmPayload, createSignedJwt, sendFcmTopics } from '../src/fcm';

async function generateTestPem(): Promise<string> {
  const keyPair = await crypto.subtle.generateKey(
    {
      name: 'RSASSA-PKCS1-v1_5',
      modulusLength: 2048,
      publicExponent: new Uint8Array([1, 0, 1]),
      hash: 'SHA-256',
    },
    true,
    ['sign', 'verify'],
  );
  const pkcs8 = await crypto.subtle.exportKey('pkcs8', keyPair.privateKey);
  const bytes = new Uint8Array(pkcs8);
  let binary = '';
  for (let i = 0; i < bytes.length; i++) binary += String.fromCharCode(bytes[i]);
  const b64 = btoa(binary);
  return `-----BEGIN PRIVATE KEY-----\n${b64}\n-----END PRIVATE KEY-----`;
}

describe('FCM HTTP v1 client', () => {
  it('builds topic payload with channel_id and data map', () => {
    const payload = buildFcmPayload({
      topic: 'ipo_open',
      title: 'IPO Open — TST',
      body: 'Test Ltd',
      data: { type: 'ipo_open', issueId: '42', symbol: 'TST' },
    });

    expect(payload).toEqual({
      message: {
        topic: 'ipo_open',
        notification: { title: 'IPO Open — TST', body: 'Test Ltd' },
        data: { type: 'ipo_open', issueId: '42', symbol: 'TST' },
        android: {
          priority: 'HIGH',
          notification: { channel_id: 'ipo_open' },
        },
      },
    });
  });

  it('signs OAuth2 JWT and posts to FCM HTTP v1 endpoint', async () => {
    const privateKey = await generateTestPem();
    const sa = {
      project_id: 'myipo-test',
      client_email: 'fcm@myipo-test.iam.gserviceaccount.com',
      private_key: privateKey,
    };

    const jwt = await createSignedJwt(sa, 1_700_000_000);
    expect(jwt.split('.')).toHaveLength(3);

    const calls: Array<{ url: string; init?: RequestInit }> = [];
    const mockFetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input);
      calls.push({ url, init });
      if (url.includes('oauth2.googleapis.com/token')) {
        return new Response(JSON.stringify({ access_token: 'mock-oauth-token' }), {
          status: 200,
          headers: { 'Content-Type': 'application/json' },
        });
      }
      return new Response(JSON.stringify({ name: 'projects/myipo-test/messages/1' }), {
        status: 200,
      });
    }) as unknown as typeof fetch;

    const result = await sendFcmTopics(
      JSON.stringify(sa),
      [
        {
          topic: 'ipo_result',
          title: 'Result Out — PHL',
          body: 'Peak Hydro Ltd',
          data: { type: 'ipo_result', issueId: '101', symbol: 'PHL' },
        },
      ],
      mockFetch,
    );

    expect(result).toEqual({ sent: 1, failed: 0 });
    expect(calls).toHaveLength(2);
    expect(calls[1].url).toBe(
      'https://fcm.googleapis.com/v1/projects/myipo-test/messages:send',
    );
    expect((calls[1].init?.headers as Record<string, string>).Authorization).toBe(
      'Bearer mock-oauth-token',
    );
  });
});
