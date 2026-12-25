import type { FirebaseServiceAccount, PushNotification } from './types';

const DEFAULT_TOKEN_URI = 'https://oauth2.googleapis.com/token';
const FCM_SCOPE = 'https://www.googleapis.com/auth/firebase.messaging';

function base64UrlEncode(input: Uint8Array | string): string {
  const bytes =
    typeof input === 'string' ? new TextEncoder().encode(input) : input;
  let binary = '';
  for (let i = 0; i < bytes.length; i++) {
    binary += String.fromCharCode(bytes[i]);
  }
  return btoa(binary).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
}

function pemToArrayBuffer(pem: string): ArrayBuffer {
  const normalized = pem
    .replace(/\\n/g, '\n')
    .replace(/-----BEGIN [^-]+-----/g, '')
    .replace(/-----END [^-]+-----/g, '')
    .replace(/\s+/g, '');
  const binary = atob(normalized);
  const bytes = new Uint8Array(binary.length);
  for (let i = 0; i < binary.length; i++) {
    bytes[i] = binary.charCodeAt(i);
  }
  return bytes.buffer;
}

export async function createSignedJwt(
  serviceAccount: FirebaseServiceAccount,
  nowSeconds: number = Math.floor(Date.now() / 1000),
): Promise<string> {
  const tokenUri = serviceAccount.token_uri || DEFAULT_TOKEN_URI;
  const header = base64UrlEncode(JSON.stringify({ alg: 'RS256', typ: 'JWT' }));
  const payload = base64UrlEncode(
    JSON.stringify({
      iss: serviceAccount.client_email,
      scope: FCM_SCOPE,
      aud: tokenUri,
      iat: nowSeconds,
      exp: nowSeconds + 3600,
    }),
  );
  const unsigned = `${header}.${payload}`;
  const key = await crypto.subtle.importKey(
    'pkcs8',
    pemToArrayBuffer(serviceAccount.private_key),
    { name: 'RSASSA-PKCS1-v1_5', hash: 'SHA-256' },
    false,
    ['sign'],
  );
  const signature = await crypto.subtle.sign(
    'RSASSA-PKCS1-v1_5',
    key,
    new TextEncoder().encode(unsigned),
  );
  return `${unsigned}.${base64UrlEncode(new Uint8Array(signature))}`;
}

export async function fetchGoogleAccessToken(
  serviceAccount: FirebaseServiceAccount,
  fetchFn: typeof fetch = fetch,
  nowSeconds: number = Math.floor(Date.now() / 1000),
): Promise<string> {
  const assertion = await createSignedJwt(serviceAccount, nowSeconds);
  const tokenUri = serviceAccount.token_uri || DEFAULT_TOKEN_URI;
  const resp = await fetchFn(tokenUri, {
    method: 'POST',
    headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
    body: new URLSearchParams({
      grant_type: 'urn:ietf:params:oauth:grant-type:jwt-bearer',
      assertion,
    }),
  });
  if (!resp.ok) {
    throw new Error(`OAuth2 token request failed (${resp.status})`);
  }
  const data = (await resp.json()) as { access_token?: string };
  if (!data.access_token) {
    throw new Error('OAuth2 response missing access_token');
  }
  return data.access_token;
}

export function buildFcmPayload(notification: PushNotification) {
  return {
    message: {
      topic: notification.topic,
      notification: {
        title: notification.title,
        body: notification.body,
      },
      data: notification.data,
      android: {
        priority: notification.topic === 'ipo_result' ? 'NORMAL' : 'HIGH',
        notification: {
          channel_id: notification.topic,
        },
      },
    },
  };
}

export async function sendFcmTopics(
  serviceAccountJson: string,
  notifications: PushNotification[],
  fetchFn: typeof fetch = fetch,
): Promise<{ sent: number; failed: number }> {
  if (notifications.length === 0) return { sent: 0, failed: 0 };
  const serviceAccount = JSON.parse(
    serviceAccountJson,
  ) as FirebaseServiceAccount;
  if (
    !serviceAccount.project_id ||
    !serviceAccount.client_email ||
    !serviceAccount.private_key
  ) {
    throw new Error('FIREBASE_SERVICE_ACCOUNT_JSON is missing required fields');
  }

  const accessToken = await fetchGoogleAccessToken(serviceAccount, fetchFn);
  const endpoint = `https://fcm.googleapis.com/v1/projects/${serviceAccount.project_id}/messages:send`;

  let sent = 0;
  let failed = 0;
  for (const note of notifications) {
    const resp = await fetchFn(endpoint, {
      method: 'POST',
      headers: {
        Authorization: `Bearer ${accessToken}`,
        'Content-Type': 'application/json',
      },
      body: JSON.stringify(buildFcmPayload(note)),
    });
    if (resp.ok) {
      sent++;
    } else {
      failed++;
    }
  }
  return { sent, failed };
}
