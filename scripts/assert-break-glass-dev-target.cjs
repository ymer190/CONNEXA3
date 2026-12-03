const EXPECTED_DEV_ORIGIN = "https://dzsacdtolxrqgwlekzdg.supabase.co";

function validateDevTarget(value) {
  if (!value) throw new Error("CONNEXA_DEV_SUPABASE_URL is required.");
  let parsed;
  try {
    parsed = new URL(value);
  } catch {
    throw new Error("CONNEXA_DEV_SUPABASE_URL must be a valid URL.");
  }

  if (
    parsed.origin !== EXPECTED_DEV_ORIGIN ||
    parsed.protocol !== "https:" ||
    parsed.username ||
    parsed.password ||
    parsed.port ||
    parsed.pathname !== "/" ||
    parsed.search ||
    parsed.hash
  ) {
    throw new Error("Refusing break-glass execution: destination must be the exact connexa-dev project URL.");
  }

  return EXPECTED_DEV_ORIGIN;
}

if (require.main === module) {
  try {
    validateDevTarget(process.env.CONNEXA_DEV_SUPABASE_URL);
    console.log("PASS: break-glass destination is the exact connexa-dev project.");
  } catch (error) {
    console.error(error.message);
    process.exit(1);
  }
}

module.exports = { validateDevTarget };
