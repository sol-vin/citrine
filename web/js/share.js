// Serverless `#v1=<base64url>` workspace sharing via native browser DEFLATE streams.

function bytesToBase64Url(bytes) {
  let bin = '';
  for (let i = 0; i < bytes.length; i++) {
    bin += String.fromCharCode(bytes[i]);
  }
  return btoa(bin).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
}

function base64UrlToBytes(b64url) {
  let b64 = b64url.replace(/-/g, '+').replace(/_/g, '/');
  while (b64.length % 4 !== 0) b64 += '=';
  const bin = atob(b64);
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) {
    out[i] = bin.charCodeAt(i);
  }
  return out;
}

export async function encodeWorkspaceToHash(workspace) {
  const jsonBytes = new TextEncoder().encode(JSON.stringify(workspace));
  if (typeof CompressionStream === 'function') {
    const cs = new CompressionStream('deflate-raw');
    const writer = cs.writable.getWriter();
    writer.write(jsonBytes);
    writer.close();
    const compressed = new Uint8Array(await new Response(cs.readable).arrayBuffer());
    return '#v1=' + bytesToBase64Url(compressed);
  }
  return '#raw=' + bytesToBase64Url(jsonBytes);
}

export async function decodeWorkspaceFromHash(hashStr) {
  if (!hashStr || hashStr.length < 4) return null;
  const clean = hashStr.startsWith('#') ? hashStr.slice(1) : hashStr;

  if (clean.startsWith('v1=')) {
    const compressed = base64UrlToBytes(clean.slice(3));
    const ds = new DecompressionStream('deflate-raw');
    const writer = ds.writable.getWriter();
    writer.write(compressed);
    writer.close();
    const raw = new Uint8Array(await new Response(ds.readable).arrayBuffer());
    return JSON.parse(new TextDecoder('utf-8').decode(raw));
  }

  if (clean.startsWith('raw=')) {
    const raw = base64UrlToBytes(clean.slice(4));
    return JSON.parse(new TextDecoder('utf-8').decode(raw));
  }

  if (clean.startsWith('code=')) {
    const code = new TextDecoder('utf-8').decode(base64UrlToBytes(clean.slice(5)));
    return {
      entry: 'main.cr',
      release: false,
      stdin: '',
      files: { 'main.cr': code },
    };
  }

  return null;
}
