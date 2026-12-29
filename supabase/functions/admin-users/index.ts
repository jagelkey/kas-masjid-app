import { serve } from "https://deno.land/std@0.224.0/http/server.ts";
import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
};

type RequestBody = {
  action?: "create" | "update" | "delete";
  user_id?: string;
  email?: string;
  password?: string;
  full_name?: string;
  username?: string;
  role?: string;
};

const allowedRoles = new Set(["admin", "ketua"]);
// Roles with cash access. A ketua has none, so they may not create, change or
// delete such an account: they could then sign in with it.
const cashRoles = new Set(["admin", "bendahara"]);
const CASH_ACCOUNT_MESSAGE =
  "Hanya admin yang bisa mengelola akun admin dan bendahara";
const validUserRoles = new Set([
  "admin",
  "ketua",
  "bendahara",
  "sekretaris",
  "viewer",
]);

function jsonResponse(body: Record<string, unknown>, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders, "Content-Type": "application/json" },
  });
}

const LAST_ADMIN_MESSAGE =
  "Tidak bisa menghapus atau menurunkan admin terakhir masjid";

// Errors from supabase-js are not always `instanceof Error` (PostgrestError
// is a plain object in some versions), so read `.message` structurally.
function errorMessage(error: unknown): string {
  if (error && typeof error === "object" && "message" in error) {
    const message = (error as { message?: unknown }).message;
    if (typeof message === "string" && message.length > 0) return message;
  }
  return error instanceof Error ? error.message : String(error);
}

// Maps a DB/Auth error to a client-facing status. Business-rule violations
// raised by triggers (last-admin guard) and duplicate accounts are the
// caller's problem (409), not a server fault (500).
function errorStatus(message: string): number {
  const lower = message.toLowerCase();
  if (lower.includes("admin terakhir")) return 409;
  if (
    lower.includes("already been registered") ||
    lower.includes("already registered") ||
    lower.includes("already exists") ||
    lower.includes("duplicate key")
  ) {
    return 409;
  }
  return 500;
}

// Defense in depth for the profiles_prevent_last_admin_removal trigger:
// refuse up front so we never half-apply an update (auth attributes changed,
// then the profiles role update rejected by the trigger).
async function isLastAdmin(
  // deno-lint-ignore no-explicit-any
  admin: any,
  userId: string,
): Promise<boolean> {
  const { data: target, error: targetError } = await admin
    .from("profiles")
    .select("role")
    .eq("id", userId)
    .maybeSingle();
  if (targetError) throw targetError;
  if ((target?.role ?? "") !== "admin") return false;

  const { count, error: countError } = await admin
    .from("profiles")
    .select("id", { count: "exact", head: true })
    .eq("role", "admin")
    .neq("id", userId);
  if (countError) throw countError;
  return (count ?? 0) === 0;
}

// Usernames are unique (case-insensitive) in profiles. Checking BEFORE
// touching auth.users keeps create/update from being half-applied: the auth
// account changed (or created) while the profiles write fails with 23505.
async function usernameTaken(
  // deno-lint-ignore no-explicit-any
  admin: any,
  username: string | undefined,
  exceptUserId?: string,
): Promise<boolean> {
  const name = (username ?? "").trim();
  if (!name) return false;
  // ilike = the index's lower(username) comparison; escape its wildcards so
  // "a_b" does not match "axb".
  const pattern = name.replace(/[\\%_]/g, (c) => "\\" + c);
  let query = admin.from("profiles").select("id").ilike("username", pattern);
  if (exceptUserId) query = query.neq("id", exceptUserId);
  const { data, error } = await query.limit(1);
  if (error) throw error;
  return (data ?? []).length > 0;
}

const USERNAME_TAKEN_MESSAGE = "Username sudah dipakai pengguna lain";

// Project tanpa key legacy tidak punya SUPABASE_SERVICE_ROLE_KEY; pakai secret
// key baru ({"default": "sb_secret_..."}) yang disuntikkan Supabase.
function adminKey(): string | undefined {
  const legacy = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (legacy) return legacy;
  try {
    return JSON.parse(Deno.env.get("SUPABASE_SECRET_KEYS") ?? "{}").default;
  } catch {
    return undefined;
  }
}

serve(async (req) => {
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }

  const supabaseUrl = Deno.env.get("SUPABASE_URL");
  const serviceRoleKey = adminKey();

  if (!supabaseUrl || !serviceRoleKey) {
    return jsonResponse(
      { success: false, error: "Supabase admin environment is not configured" },
      500,
    );
  }

  const authHeader = req.headers.get("Authorization") ?? "";
  const token = authHeader.replace("Bearer ", "").trim();
  if (!token) {
    return jsonResponse({ success: false, error: "Missing bearer token" }, 401);
  }

  const admin = createClient(supabaseUrl, serviceRoleKey, {
    auth: { persistSession: false, autoRefreshToken: false },
  });

  const { data: authData, error: authError } = await admin.auth.getUser(token);
  if (authError || !authData.user) {
    return jsonResponse({ success: false, error: "Invalid bearer token" }, 401);
  }

  const { data: callerProfile, error: profileError } = await admin
    .from("profiles")
    .select("role")
    .eq("id", authData.user.id)
    .maybeSingle();

  if (profileError) {
    return jsonResponse({ success: false, error: profileError.message }, 500);
  }

  if (!allowedRoles.has(callerProfile?.role ?? "")) {
    return jsonResponse({ success: false, error: "Access denied" }, 403);
  }
  const callerRole = callerProfile?.role ?? "";

  let body: RequestBody;
  try {
    body = await req.json();
  } catch {
    return jsonResponse({ success: false, error: "Invalid JSON body" }, 400);
  }

  const role = body.role ?? "viewer";
  if (body.role && !validUserRoles.has(role)) {
    return jsonResponse({ success: false, error: "Invalid role" }, 400);
  }

  try {
    if (body.action === "create") {
      if (!body.email || !body.password || !body.full_name) {
        return jsonResponse(
          { success: false, error: "email, password, and full_name are required" },
          400,
        );
      }

      if (cashRoles.has(role) && callerRole !== "admin") {
        return jsonResponse({ success: false, error: CASH_ACCOUNT_MESSAGE }, 403);
      }

      if (await usernameTaken(admin, body.username)) {
        return jsonResponse({ success: false, error: USERNAME_TAKEN_MESSAGE }, 409);
      }

      // One-shot permit consumed by handle_new_user(). Auth inserts the
      // auth.users row BEFORE it writes app_metadata, so the trigger cannot
      // rely on provisioned_by_admin alone (see 20261210 migration).
      const permitEmail = body.email.trim().toLowerCase();
      const { error: permitError } = await admin
        .from("user_provisioning")
        .upsert({ email: permitEmail, created_at: new Date().toISOString() });
      if (permitError) throw permitError;

      const { data, error } = await admin.auth.admin.createUser({
        email: body.email,
        password: body.password,
        email_confirm: true,
        // handle_new_user() rejects every signup once an admin exists unless
        // the account was provisioned by an admin. app_metadata can only be
        // set with the service role, so clients cannot forge this flag.
        app_metadata: { provisioned_by_admin: true },
        user_metadata: {
          full_name: body.full_name,
          username: body.username,
          role,
        },
      });
      // On success the trigger already consumed the permit; on failure the
      // transaction rolled back, so remove it ourselves.
      await admin.from("user_provisioning").delete().eq("email", permitEmail);
      if (error) throw error;

      const userId = data.user?.id;
      if (!userId) {
        return jsonResponse({ success: false, error: "User was not created" }, 500);
      }

      const { error: upsertError } = await admin.from("profiles").upsert({
        id: userId,
        email: body.email,
        full_name: body.full_name,
        username: body.username,
        role,
      });
      if (upsertError) {
        // Don't leave a login without a profile behind: it can't be used and
        // blocks every retry with "email already registered".
        await admin.auth.admin.deleteUser(userId);
        throw upsertError;
      }

      return jsonResponse({ success: true, user_id: userId });
    }

    if (body.action === "update") {
      if (!body.user_id) {
        return jsonResponse({ success: false, error: "user_id is required" }, 400);
      }

      // A ketua may not grant a cash role, nor modify an account that has one.
      if (callerRole !== "admin") {
        const { data: targetProfile, error: targetError } = await admin
          .from("profiles")
          .select("id, role")
          .eq("id", body.user_id)
          .maybeSingle();
        // Not knowing the target's role must not let the change through.
        if (targetError) throw targetError;
        if (cashRoles.has(role) || cashRoles.has(targetProfile?.role ?? "")) {
          return jsonResponse({ success: false, error: CASH_ACCOUNT_MESSAGE }, 403);
        }
        // A ketua has no cash access; picking their own role would give it to
        // them. Sending the current role back (a password change) is fine.
        // Compare the id the database returns: it matches user_id in any
        // spelling (upper case too), a string comparison would not.
        if (targetProfile?.id === authData.user.id && body.role && role !== callerRole) {
          return jsonResponse(
            { success: false, error: "You cannot change your own role" },
            403,
          );
        }
      }

      if (body.role && role !== "admin" && (await isLastAdmin(admin, body.user_id))) {
        return jsonResponse({ success: false, error: LAST_ADMIN_MESSAGE }, 409);
      }

      if (await usernameTaken(admin, body.username, body.user_id)) {
        return jsonResponse({ success: false, error: USERNAME_TAKEN_MESSAGE }, 409);
      }

      const attributes: Record<string, unknown> = {
        user_metadata: {
          full_name: body.full_name,
          username: body.username,
          ...(body.role ? { role: body.role } : {}),
        },
      };
      if (body.email) attributes.email = body.email;
      if (body.password) attributes.password = body.password;

      const { error } = await admin.auth.admin.updateUserById(
        body.user_id,
        attributes,
      );
      if (error) throw error;

      const { data, error: profileUpdateError } = await admin
        .from("profiles")
        .update({
          email: body.email,
          full_name: body.full_name,
          username: body.username,
          // Only when the caller sent one: defaulting to "viewer" here would
          // silently demote anyone updated by a caller that left it out.
          ...(body.role ? { role: body.role } : {}),
        })
        .eq("id", body.user_id)
        .select("updated_at")
        .single();
      if (profileUpdateError) throw profileUpdateError;

      return jsonResponse({
        success: true,
        user_id: body.user_id,
        updated_at: data?.updated_at,
      });
    }

    if (body.action === "delete") {
      if (!body.user_id) {
        return jsonResponse({ success: false, error: "user_id is required" }, 400);
      }

      // Deleting yourself ends the session mid-request and, for a sole
      // ketua/admin, leaves nobody to manage users.
      if (body.user_id === authData.user.id) {
        return jsonResponse(
          { success: false, error: "Tidak bisa menghapus akun Anda sendiri" },
          409,
        );
      }

      // A ketua may not delete an account with cash access.
      if (callerRole !== "admin") {
        const { data: targetProfile, error: targetError } = await admin
          .from("profiles")
          .select("role")
          .eq("id", body.user_id)
          .maybeSingle();
        if (targetError) throw targetError;
        if (cashRoles.has(targetProfile?.role ?? "")) {
          return jsonResponse({ success: false, error: CASH_ACCOUNT_MESSAGE }, 403);
        }
      }

      if (await isLastAdmin(admin, body.user_id)) {
        return jsonResponse({ success: false, error: LAST_ADMIN_MESSAGE }, 409);
      }

      // Check the profile delete: the last-admin trigger raises here, and
      // ignoring it went on to delete the auth account anyway.
      const { error: profileDeleteError } = await admin
        .from("profiles")
        .delete()
        .eq("id", body.user_id);
      if (profileDeleteError) throw profileDeleteError;
      const { error } = await admin.auth.admin.deleteUser(body.user_id);
      if (error && !error.message.toLowerCase().includes("not found")) {
        throw error;
      }

      return jsonResponse({ success: true, user_id: body.user_id });
    }

    return jsonResponse({ success: false, error: "Unknown action" }, 400);
  } catch (error) {
    const message = errorMessage(error);
    return jsonResponse({ success: false, error: message }, errorStatus(message));
  }
});
