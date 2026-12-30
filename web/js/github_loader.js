// =============================================================================
// Citrine Web Studio — Pure-Browser GitHub Repository Loader (`Load` Tab)
// =============================================================================
// Pulls any Citrine PlayStation 2 game repository directly from GitHub into the
// active browser workspace with zero backend proxy, compatible with Cross-Origin
// Isolation (`SharedArrayBuffer` / COEP `require-corp`):
//   1. `GET https://api.github.com/repos/{owner}/{repo}`
//   2. `GET https://api.github.com/repos/{owner}/{repo}/git/trees/{ref}?recursive=1`
//   3. 12-way parallel source hydration (`raw.githubusercontent.com` or `/git/blobs`)
//   4. Instant lazy OPFS binary registration + transparent Git LFS resolution
//      via `media.githubusercontent.com`!
// =============================================================================

import { isTextPath, formatBytes } from './storage.js';

const GITHUB_TOKEN_STORAGE_KEY = 'citrine_github_pat_v1';

const EXCLUDED_DIR_PREFIXES = [
  '.git/',
  '.github/',
  '.vscode/',
  '.idea/',
  '.gemini/',
  '.trail/',
  '.shards/',
  '.citrine/',
  'node_modules/',
  'build/',
  'dist/',
  'runtime/bin/',
  'docs/screenshots/',
  'docs/site/',
];

const EXCLUDED_EXACT_NAMES = new Set([
  '.gitignore',
  '.gitattributes',
  '.gitmodules',
  '.editorconfig',
  '.DS_Store',
  'Thumbs.db',
]);

const EXCLUDED_BINARY_OUTPUT_EXTS = new Set([
  '.iso',
  '.elf',
  '.cbc',
  '.cbcsym',
  '.exe',
  '.dll',
  '.so',
  '.dylib',
  '.a',
  '.lib',
  '.o',
  '.obj',
  '.pdb',
  '.ilk',
]);

export function getSavedGitHubToken() {
  try {
    return localStorage.getItem(GITHUB_TOKEN_STORAGE_KEY) || '';
  } catch (_) {
    return '';
  }
}

export function saveGitHubToken(token) {
  try {
    const clean = String(token || '').trim();
    if (clean) {
      localStorage.setItem(GITHUB_TOKEN_STORAGE_KEY, clean);
    } else {
      localStorage.removeItem(GITHUB_TOKEN_STORAGE_KEY);
    }
  } catch (_) {}
}

export function encodeGitHubPath(relPath) {
  return String(relPath || '')
    .split('/')
    .filter((s) => s.length > 0)
    .map((seg) => encodeURIComponent(seg))
    .join('/');
}

/**
 * Parses flexible GitHub repository identifiers:
 *   - `owner/repo`
 *   - `owner/repo@branch` or `owner/repo#tag`
 *   - `https://github.com/owner/repo[.git]`
 *   - `https://github.com/owner/repo/tree/<ref>[/<subdir>]`
 *   - `git@github.com:owner/repo.git`
 */
export function parseGitHubRepoSpec(rawInput, explicitRef = '') {
  let str = String(rawInput || '').trim();
  if (!str) {
    throw new Error('Enter a GitHub repository (e.g. sol-vin/solo_oasis_ps2 or https://github.com/owner/repo).');
  }

  let owner = '';
  let repo = '';
  let ref = String(explicitRef || '').trim();
  let subdir = '';

  // SSH syntax: git@github.com:owner/repo.git
  const sshMatch = str.match(/^git@github\.com:([^/]+)\/([^/#@]+?)(?:\.git)?$/i);
  if (sshMatch) {
    owner = sshMatch[1];
    repo = sshMatch[2];
    return { owner, repo, ref, subdir };
  }

  // Full HTTPS URL or github.com/... without scheme
  if (/^(?:https?:\/\/)?(?:www\.)?github\.com\//i.test(str)) {
    if (!/^https?:\/\//i.test(str)) str = `https://${str}`;
    let urlObj;
    try {
      urlObj = new URL(str);
    } catch (_) {
      throw new Error(`Invalid GitHub URL: ${rawInput}`);
    }
    const parts = urlObj.pathname
      .split('/')
      .map((p) => decodeURIComponent(p))
      .filter(Boolean);
    if (parts.length < 2) {
      throw new Error('GitHub URL must include both owner and repository name (https://github.com/owner/repo).');
    }
    owner = parts[0];
    repo = parts[1].replace(/\.git$/i, '');

    if ((parts[2] === 'tree' || parts[2] === 'blob') && parts.length >= 4) {
      if (!ref) ref = parts[3];
      if (parts.length > 4) {
        subdir = parts.slice(4).join('/').replace(/^\/+|\/+$/g, '');
        if (parts[2] === 'blob') {
          const slash = subdir.lastIndexOf('/');
          subdir = slash >= 0 ? subdir.slice(0, slash) : '';
        }
      }
    }
    return { owner, repo, ref, subdir };
  }

  // Short slug syntax: owner/repo[@ref][#ref][/subdir]
  let refSuffix = '';
  const atIdx = str.indexOf('@');
  const hashIdx = str.indexOf('#');
  const splitIdx = atIdx >= 0 ? atIdx : hashIdx;
  if (splitIdx > 0) {
    refSuffix = str.slice(splitIdx + 1).trim();
    str = str.slice(0, splitIdx).trim();
  }

  const segs = str.replace(/^\/+|\/+$/g, '').split('/').filter(Boolean);
  if (segs.length < 2) {
    throw new Error('Repository must be formatted as owner/repo (e.g. sol-vin/solo_oasis_ps2).');
  }
  owner = segs[0];
  repo = segs[1].replace(/\.git$/i, '');
  if (segs.length > 2) {
    subdir = segs.slice(2).join('/');
  }
  if (!ref && refSuffix) {
    ref = refSuffix;
  }

  return { owner, repo, ref, subdir };
}

export function shouldIncludeRepoPath(relPath) {
  const clean = String(relPath || '').replace(/\\/g, '/').replace(/^\/+/, '');
  if (!clean || clean.includes('..')) return false;
  const lower = clean.toLowerCase();

  for (const pfx of EXCLUDED_DIR_PREFIXES) {
    if (lower.startsWith(pfx)) return false;
  }

  const base = clean.includes('/') ? clean.slice(clean.lastIndexOf('/') + 1) : clean;
  if (EXCLUDED_EXACT_NAMES.has(base)) return false;

  const dot = lower.lastIndexOf('.');
  if (dot >= 0) {
    const ext = lower.slice(dot);
    if (EXCLUDED_BINARY_OUTPUT_EXTS.has(ext)) return false;
  }

  return true;
}

function buildApiHeaders(token, rawAccept = false) {
  const headers = {
    Accept: rawAccept ? 'application/vnd.github.raw' : 'application/vnd.github+json',
  };
  const cleanTok = String(token || '').trim();
  if (cleanTok) {
    headers.Authorization = `Bearer ${cleanTok}`;
  }
  return headers;
}

function parseGitLfsPointer(text) {
  if (!text || text.length > 320) return null;
  if (!text.startsWith('version https://git-lfs.github.com/spec/v1')) return null;
  const oidMatch = text.match(/oid sha256:([0-9a-f]{64})/i);
  const sizeMatch = text.match(/size (\d+)/i);
  return {
    oid: oidMatch ? oidMatch[1] : '',
    size: sizeMatch ? Number(sizeMatch[1]) : 0,
  };
}

function inferEntryAndTitle(textFiles, fallbackTitle) {
  let projectTitle = fallbackTitle;
  let shardMain = '';

  const shardYml = textFiles['shard.yml'] || textFiles['shard.yaml'] || '';
  if (shardYml) {
    const nameMatch = shardYml.match(/^\s*name:\s*([^\r\n#]+)/m);
    if (nameMatch && nameMatch[1].trim()) {
      projectTitle = nameMatch[1].trim().replace(/^["']|["']$/g, '');
    }
    const mainMatch = shardYml.match(/^\s*main:\s*([^\r\n#]+)/m);
    if (mainMatch && mainMatch[1].trim()) {
      const cand = mainMatch[1].trim().replace(/^["']|["']$/g, '').replace(/^\.\//, '');
      if (textFiles[cand] !== undefined) {
        shardMain = cand;
      }
    }
  }

  const crFiles = Object.keys(textFiles).filter((p) => p.endsWith('.cr')).sort();
  const entry =
    textFiles['main.cr'] !== undefined
      ? 'main.cr'
      : shardMain ||
        crFiles.find((p) => !p.startsWith('tools/') && !p.startsWith('spec/')) ||
        crFiles[0] ||
        'main.cr';

  return { projectTitle, entry };
}

/**
 * Pulls a GitHub repository into a Citrine Web Studio project structure.
 */
export async function pullGitHubRepository(rawSpec, options = {}) {
  const token = options.token !== undefined ? String(options.token || '').trim() : getSavedGitHubToken();
  const onProgress = typeof options.onProgress === 'function' ? options.onProgress : null;
  const parsed = parseGitHubRepoSpec(rawSpec, options.ref || '');
  const { owner, repo } = parsed;

  if (onProgress) {
    onProgress(`Querying GitHub repository ${owner}/${repo}…`, 10);
  }

  // 1. Fetch repository metadata (default_branch, private flag, description)
  const repoApiUrl = `https://api.github.com/repos/${encodeURIComponent(owner)}/${encodeURIComponent(repo)}`;
  const repoResp = await fetch(repoApiUrl, { headers: buildApiHeaders(token, false) });
  if (!repoResp.ok) {
    if (repoResp.status === 404) {
      throw new Error(
        token
          ? `Repository '${owner}/${repo}' was not found on GitHub (or your token lacks access).`
          : `Repository '${owner}/${repo}' was not found (if private, click Token and provide a GitHub PAT).`
      );
    }
    if (repoResp.status === 401) {
      throw new Error('GitHub authentication failed (401) — check or clear your GitHub Personal Access Token.');
    }
    if (repoResp.status === 403 || repoResp.status === 429) {
      throw new Error('GitHub API rate limit reached — expand Token and add a GitHub PAT for 5,000 req/hr.');
    }
    throw new Error(`GitHub API error HTTP ${repoResp.status} querying ${owner}/${repo}.`);
  }

  const repoMeta = await repoResp.json();
  const canonicalOwner = (repoMeta.owner && repoMeta.owner.login) || owner;
  const canonicalRepo = repoMeta.name || repo;
  const isPrivate = Boolean(repoMeta.private);
  let resolvedRef = parsed.ref || repoMeta.default_branch || 'main';
  let subdir = parsed.subdir || '';

  if (onProgress) {
    onProgress(`Fetching file tree for ${canonicalOwner}/${canonicalRepo}@${resolvedRef}…`, 22);
  }

  // 2. Fetch recursive Git tree in a single API call
  const treeApiUrl = `https://api.github.com/repos/${encodeURIComponent(canonicalOwner)}/${encodeURIComponent(canonicalRepo)}/git/trees/${encodeURIComponent(resolvedRef)}?recursive=1`;
  const treeResp = await fetch(treeApiUrl, { headers: buildApiHeaders(token, false) });
  if (!treeResp.ok) {
    if (treeResp.status === 404) {
      throw new Error(`Branch, tag, or commit '${resolvedRef}' was not found in ${canonicalOwner}/${canonicalRepo}.`);
    }
    throw new Error(`GitHub Trees API error HTTP ${treeResp.status} for ${canonicalOwner}/${canonicalRepo}@${resolvedRef}.`);
  }

  const treeJson = await treeResp.json();
  const rawBlobs = Array.isArray(treeJson.tree) ? treeJson.tree.filter((n) => n && n.type === 'blob' && n.path) : [];
  if (rawBlobs.length === 0) {
    throw new Error(`Repository ${canonicalOwner}/${canonicalRepo}@${resolvedRef} contains no files.`);
  }

  const subdirPrefix = subdir ? `${subdir.replace(/^\/+|\/+$/g, '')}/` : '';
  const sourceEntries = [];
  const binaryEntries = [];

  for (const blob of rawBlobs) {
    const fullRepoPath = String(blob.path).replace(/\\/g, '/');
    if (subdirPrefix) {
      if (!fullRepoPath.startsWith(subdirPrefix)) continue;
    }
    const relPath = subdirPrefix ? fullRepoPath.slice(subdirPrefix.length) : fullRepoPath;
    if (!shouldIncludeRepoPath(relPath)) continue;

    const size = Number(blob.size || 0);
    if (isTextPath(relPath) && size <= 512 * 1024) {
      sourceEntries.push({ relPath, fullRepoPath, sha: blob.sha, size });
    } else {
      binaryEntries.push({ relPath, fullRepoPath, sha: blob.sha, size });
    }
  }

  if (sourceEntries.length === 0 && binaryEntries.length === 0) {
    throw new Error(
      subdir
        ? `No Citrine source or asset files found under '${subdir}' in ${canonicalOwner}/${canonicalRepo}.`
        : `No Citrine source or asset files found in ${canonicalOwner}/${canonicalRepo}.`
    );
  }

  // 3. Parallel 12-way download of Crystal & text source files
  const textFiles = {};
  const concurrency = Math.min(12, Math.max(1, sourceEntries.length));
  let cursor = 0;
  let completedSources = 0;

  async function fetchOneSource(ent) {
    const rawUrl = isPrivate
      ? `https://api.github.com/repos/${encodeURIComponent(canonicalOwner)}/${encodeURIComponent(canonicalRepo)}/git/blobs/${encodeURIComponent(ent.sha)}`
      : `https://raw.githubusercontent.com/${encodeURIComponent(canonicalOwner)}/${encodeURIComponent(canonicalRepo)}/${encodeGitHubPath(resolvedRef)}/${encodeGitHubPath(ent.fullRepoPath)}`;
    const fetchOpts = isPrivate ? { headers: buildApiHeaders(token, true) } : { mode: 'cors' };
    const resp = await fetch(rawUrl, fetchOpts);
    if (!resp.ok) {
      throw new Error(`HTTP ${resp.status} fetching ${ent.relPath} from GitHub`);
    }
    let content = await resp.text();

    // Transparently resolve Git LFS pointer if a text/JSON/OBJ/GLTF file was stored in LFS
    const lfsPtr = !isPrivate ? parseGitLfsPointer(content) : null;
    if (lfsPtr) {
      const mediaUrl = `https://media.githubusercontent.com/media/${encodeURIComponent(canonicalOwner)}/${encodeURIComponent(canonicalRepo)}/${encodeGitHubPath(resolvedRef)}/${encodeGitHubPath(ent.fullRepoPath)}`;
      const lfsResp = await fetch(mediaUrl, { mode: 'cors' });
      if (lfsResp.ok) {
        content = await lfsResp.text();
      }
    }

    textFiles[ent.relPath] = content;
    completedSources++;
    if (onProgress && (completedSources === sourceEntries.length || completedSources % 4 === 0)) {
      const pct = 28 + Math.round((completedSources / Math.max(1, sourceEntries.length)) * 64);
      onProgress(
        `Pulling sources (${completedSources}/${sourceEntries.length}): ${ent.relPath}…`,
        pct
      );
    }
  }

  const workers = Array.from({ length: concurrency }, async () => {
    while (cursor < sourceEntries.length) {
      const idx = cursor++;
      await fetchOneSource(sourceEntries[idx]);
    }
  });
  await Promise.all(workers);

  // 4. Register binary game assets lazily for instant workspace boot + parallel OPFS/LFS hydration
  const binaryFiles = {};
  let totalBinaryBytes = 0;
  for (const ent of binaryEntries) {
    const rawUrl = isPrivate
      ? `https://api.github.com/repos/${encodeURIComponent(canonicalOwner)}/${encodeURIComponent(canonicalRepo)}/git/blobs/${encodeURIComponent(ent.sha)}`
      : `https://raw.githubusercontent.com/${encodeURIComponent(canonicalOwner)}/${encodeURIComponent(canonicalRepo)}/${encodeGitHubPath(resolvedRef)}/${encodeGitHubPath(ent.fullRepoPath)}`;
    const lfsUrl = isPrivate
      ? null
      : `https://media.githubusercontent.com/media/${encodeURIComponent(canonicalOwner)}/${encodeURIComponent(canonicalRepo)}/${encodeGitHubPath(resolvedRef)}/${encodeGitHubPath(ent.fullRepoPath)}`;

    binaryFiles[ent.relPath] = {
      size: ent.size,
      sha: ent.sha,
      url: rawUrl,
      lfsUrl,
      requiresAuth: isPrivate,
    };
    totalBinaryBytes += ent.size;
  }

  if (Object.keys(textFiles).length === 0) {
    textFiles['main.cr'] = 'require "citrine"\n';
  }

  const fallbackName = subdir ? `${canonicalRepo}/${subdir}` : canonicalRepo;
  const { projectTitle, entry } = inferEntryAndTitle(textFiles, fallbackName);

  if (onProgress) {
    onProgress(
      `Loaded ${canonicalOwner}/${canonicalRepo}@${resolvedRef} (${sourceEntries.length} source files, ${binaryEntries.length} assets • ${formatBytes(totalBinaryBytes)})`,
      100
    );
  }

  return {
    name: projectTitle,
    entry,
    textFiles,
    binaryFiles,
    githubSource: {
      owner: canonicalOwner,
      repo: canonicalRepo,
      fullName: `${canonicalOwner}/${canonicalRepo}`,
      ref: resolvedRef,
      subdir,
      isPrivate,
      description: repoMeta.description || '',
      htmlUrl:
        subdir
          ? `https://github.com/${canonicalOwner}/${canonicalRepo}/tree/${encodeURIComponent(resolvedRef)}/${encodeGitHubPath(subdir)}`
          : repoMeta.html_url || `https://github.com/${canonicalOwner}/${canonicalRepo}`,
      sourceCount: sourceEntries.length,
      assetCount: binaryEntries.length,
      assetBytes: totalBinaryBytes,
      truncated: Boolean(treeJson.truncated),
      pulledAt: Date.now(),
    },
  };
}
