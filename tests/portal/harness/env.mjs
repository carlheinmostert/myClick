// Required / optional environment for portal E2E. Fail loud on missing secrets
// when a live case is about to run — never invent defaults that point at prod
// by accident.

export function requireEnv(name) {
  const value = process.env[name];
  if (!value || !String(value).trim()) {
    throw new Error(`portal-e2e: missing required env ${name}`);
  }
  return String(value).trim();
}

export function optionalEnv(name, fallback = undefined) {
  const value = process.env[name];
  if (value == null || !String(value).trim()) return fallback;
  return String(value).trim();
}

export function stagingConfig() {
  return {
    supabaseUrl: requireEnv("PORTAL_SUPABASE_URL"),
    serviceRoleKey: requireEnv("PORTAL_SUPABASE_SERVICE_ROLE_KEY"),
    adminEmail: requireEnv("PORTAL_ADMIN_EMAIL"),
    // Default: serve the console from this worktree. Override to hit a deployed
    // preview / myclick.camera when exercising virtual-authenticator against the
    // real RP ID.
    baseUrl: optionalEnv("PORTAL_BASE_URL", "http://127.0.0.1:4177"),
    orgName: optionalEnv("PORTAL_TEST_ORG_NAME", "A19 Portal E2E"),
  };
}

export function hasStagingSecrets() {
  return Boolean(
    process.env.PORTAL_SUPABASE_URL?.trim() &&
      process.env.PORTAL_SUPABASE_SERVICE_ROLE_KEY?.trim() &&
      process.env.PORTAL_ADMIN_EMAIL?.trim(),
  );
}
