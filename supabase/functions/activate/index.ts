// First login for an invited employee.
// Sends an activation link to the invited email. The person sets their password only after opening that link,
// which proves they own the mailbox.
//
// Before: this function created the login with whatever password the caller sent, for any invited email that
// was not active yet, and marked the email as confirmed. Anyone who knew or guessed an invited email (including an
// invited HR admin) could take that account before the real person did.
import { createClient } from "npm:@supabase/supabase-js@2.45.4";

// Set APP_ORIGIN to the app address, for example https://belajar.bigma.id. Links in emails go back there.
const APP_ORIGIN = Deno.env.get("APP_ORIGIN") ?? "";

const cors = {
  "Access-Control-Allow-Origin": APP_ORIGIN || "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Vary": "Origin",
};
const json = (b: unknown, status = 200) =>
  new Response(JSON.stringify(b), { status, headers: { ...cors, "Content-Type": "application/json" } });

// Same answer whether or not the email was invited, so the form cannot be used to test which emails work here.
const SENT = { ok: true, message: "Jika email Anda sudah didaftarkan HR, tautan aktivasi sudah dikirim ke email itu." };

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return json({ error: "Metode tidak didukung." }, 405);
  try {
    const { email } = await req.json();
    const e = String(email ?? "").trim().toLowerCase();
    if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(e) || e.length > 254) return json({ error: "Isi email kantor yang benar." }, 400);

    const admin = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);
    const { data: inv } = await admin.from("invites").select("id,status").eq("email", e).eq("status", "sent").limit(1).maybeSingle();
    if (!inv) return json(SENT);

    const redirectTo = `${APP_ORIGIN || new URL(req.url).origin}/password?set=1`;
    const { error } = await admin.auth.admin.inviteUserByEmail(e, { redirectTo });
    if (error) {
      // The login may already exist from an earlier link that was never opened: send a fresh set-password link.
      const { error: e2 } = await admin.auth.resetPasswordForEmail(e, { redirectTo });
      if (e2) console.error("activate: could not send link", e2.message);
    }
    return json(SENT);
  } catch (err) {
    console.error("activate failed", err);
    return json({ error: "Ada masalah di server. Coba lagi beberapa menit lagi." }, 500);
  }
});
