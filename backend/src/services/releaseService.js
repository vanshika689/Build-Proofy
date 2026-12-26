const keepMs = 60 * 60_000;
const retryMs = 5 * 60_000;

// Release tags look like v1.2.0+5, where 5 is the Android build number
export function parseRelease(release) {
  const tag = /^v(\d+\.\d+\.\d+)\+(\d+)$/.exec(release?.tag_name ?? '');
  if (!tag || release.draft || release.prerelease) return null;
  const apk = release.assets?.find((asset) => asset.name.endsWith('.apk'));
  if (!apk) return null;
  return {
    version: tag[1],
    build: Number(tag[2]),
    url: release.html_url,
    publishedAt: release.published_at,
    notes: String(release.body ?? '').slice(0, 2000),
    sha256: /^sha256:([0-9a-f]{64})$/.exec(apk.digest ?? '')?.[1] ?? null,
  };
}

export function createReleaseService({ env, github, logger }) {
  let cached = { value: null, until: 0 };

  return {
    async latest() {
      if (!env.RELEASE_REPOSITORY || cached.until > Date.now()) return cached.value;
      try {
        const { data } = await github.get(`/repos/${env.RELEASE_REPOSITORY}/releases/latest`);
        cached = { value: parseRelease(data), until: Date.now() + keepMs };
      } catch (error) {
        logger.warn({ err: error }, 'latest release is unknown');
        cached = { ...cached, until: Date.now() + retryMs };
      }
      return cached.value;
    },
  };
}
