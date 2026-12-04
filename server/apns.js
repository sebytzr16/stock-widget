// Sends push notifications through Apple's HTTP/2 API with a .p8 token key.
import { createSign } from 'node:crypto';
import { readFileSync } from 'node:fs';
import http2 from 'node:http2';

const HOSTS = { production: 'https://api.push.apple.com', sandbox: 'https://api.sandbox.push.apple.com' };

export function createApns({ keyPath, keyId, teamId, topic }) {
  if (!keyPath || !keyId || !teamId || !topic) {
    console.log('APNs is not configured: notifications will be logged, not sent.');
    return { configured: false, async send(_device, payload) { console.log('would push:', JSON.stringify(payload.aps.alert)); return 'logged'; } };
  }
  const key = readFileSync(keyPath, 'utf8');
  let token = null;
  let issued = 0;
  const sessions = {};

  // Apple wants the same token reused for 20 to 60 minutes.
  function bearer() {
    const now = Math.floor(Date.now() / 1000);
    if (token && now - issued < 40 * 60) return token;
    const encode = (value) => Buffer.from(JSON.stringify(value)).toString('base64url');
    const unsigned = `${encode({ alg: 'ES256', kid: keyId })}.${encode({ iss: teamId, iat: now })}`;
    const signature = createSign('SHA256').update(unsigned).sign({ key, dsaEncoding: 'ieee-p1363' }).toString('base64url');
    token = `${unsigned}.${signature}`;
    issued = now;
    return token;
  }

  function session(environment) {
    let current = sessions[environment];
    if (current && !current.closed && !current.destroyed) return current;
    current = http2.connect(HOSTS[environment]);
    current.on('error', (error) => console.error(`apns ${environment}:`, error.message));
    current.on('goaway', () => current.close());
    current.unref();
    sessions[environment] = current;
    return current;
  }

  return {
    configured: true,
    /** Resolves to 'sent', 'gone' (the device token is no longer valid) or 'failed'. */
    send(device, payload) {
      return new Promise((resolve) => {
        const body = JSON.stringify(payload);
        let request;
        try {
          request = session(device.sandbox ? 'sandbox' : 'production').request({
            ':method': 'POST',
            ':path': `/3/device/${device.token}`,
            authorization: `bearer ${bearer()}`,
            'apns-topic': topic,
            'apns-push-type': 'alert',
            'apns-priority': '10',
            'apns-expiration': String(Math.floor(Date.now() / 1000) + 3600),
            'content-type': 'application/json',
          });
        } catch (error) {
          console.error('apns:', error.message);
          return resolve('failed');
        }
        let status = 0;
        let text = '';
        request.setTimeout(15_000, () => request.close(http2.constants.NGHTTP2_CANCEL));
        request.on('response', (headers) => { status = headers[':status']; });
        request.on('data', (chunk) => { text += chunk; });
        request.on('error', (error) => { console.error('apns:', error.message); resolve('failed'); });
        request.on('close', () => {
          if (status === 200) return resolve('sent');
          let reason = '';
          try { reason = JSON.parse(text).reason; } catch {}
          console.error(`apns: ${status} ${reason}`);
          resolve(status === 410 || reason === 'BadDeviceToken' || reason === 'Unregistered' ? 'gone' : 'failed');
        });
        request.end(body);
      });
    },
  };
}
