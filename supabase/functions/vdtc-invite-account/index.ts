import { createClient } from "npm:@supabase/supabase-js@2.95.3";

const dashboard = "https://quangddstcqbi-bit.github.io/vdtcstc/giai-ngan-truc-tuyen.html";
const dashboardOrigin = new URL(dashboard).origin;
const authOptions = { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false };
const headers = {
  "Access-Control-Allow-Origin": dashboardOrigin,
  "Access-Control-Allow-Headers": "authorization, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Cache-Control": "no-store",
  "Vary": "Origin",
  "X-Content-Type-Options": "nosniff",
};

function response(status, body) {
  return new Response(JSON.stringify(body), { status, headers: { ...headers, "Content-Type": "application/json" } });
}

function readKey(env, fallback) {
  const raw = Deno.env.get(env);
  if (raw) {
    const keys = JSON.parse(raw);
    if (typeof keys?.default === "string") return keys.default;
    const key = Object.values(keys??{}).find(value => typeof value==="string");
    if (typeof key==="string") return key;
  }
  return Deno.env.get(fallback);
}

Deno.serve(async (req) => {
  const origin = req.headers.get("origin");
  if (origin && origin !== dashboardOrigin) return response(403, { message: "Trang gửi yêu cầu chưa được phép." });
  if (req.method === "OPTIONS") return new Response(null, { status: 204, headers });
  if (req.method !== "POST") return response(405, { message: "Hãy tạo lời mời từ Dashboard." });

  const authorization = req.headers.get("authorization");
  const token = authorization?.match(/^Bearer ([\w-]+\.[\w-]+\.[\w-]+)$/i)?.[1];
  if (!token) return response(401, { message: "Cần đăng nhập để mời tài khoản." });

  try {
    const projectUrl = Deno.env.get("SUPABASE_URL");
    const publicKey = readKey("SUPABASE_PUBLISHABLE_KEYS", "SUPABASE_ANON_KEY");
    if (!projectUrl || !publicKey) return response(503, { message: "Dịch vụ mời tài khoản chưa sẵn sàng." });

    const caller = createClient(projectUrl, publicKey, {
      auth: authOptions,
      global: { headers: { Authorization: "Bearer " + token } },
    });
    const { data: user, error: authError } = await caller.auth.getUser(token);
    if (authError || !user.user?.id) return response(401, { message: "Phiên đăng nhập đã hết hoặc không hợp lệ." });

    const { data: profile, error: profileError } = await caller.rpc("vdtc_profile");
    if (profileError) return response(503, { message: "Chưa xác minh được quyền quản trị. Vui lòng thử lại." });
    if (!Array.isArray(profile) || !profile.some(row => row.role === "admin")) {
      return response(403, { message: "Chỉ quản trị viên được mời tài khoản." });
    }

    let body;
    try {
      const raw = await req.text();
      if (raw.length > 2048) return response(400, { message: "Yêu cầu vượt kích thước cho phép." });
      body = JSON.parse(raw);
    } catch {
      return response(400, { message: "Dữ liệu lời mời không hợp lệ." });
    }
    const email = typeof body?.email === "string" ? body.email.trim().toLowerCase() : "";
    if (email.length>254 || !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email) || !["link","email"].includes(body?.method)) {
      return response(400, { message: "Kiểm tra địa chỉ email và cách gửi lời mời." });
    }

    const { data: existing, error: lookupError } = await caller.rpc("vdtc_admin_members").eq("email", email);
    if (lookupError) return response(503, { message: "Chưa kiểm tra được tài khoản nhận lời mời." });
    if (existing?.some(row=>row.member_role==="admin")) {
      return response(409, { message: "Email này đã có quyền quản trị." });
    }

    const serviceKey = readKey("SUPABASE_SECRET_KEYS", "SUPABASE_SERVICE_ROLE_KEY");
    if (!serviceKey) return response(503, { message: "Dịch vụ mời tài khoản chưa sẵn sàng." });
    const admin = createClient(projectUrl, serviceKey, { auth: authOptions });
    const method = body.method;
    const result = method === "email"
      ? await admin.auth.admin.inviteUserByEmail(email, { redirectTo: dashboard })
      : await admin.auth.admin.generateLink({ type: "invite", email, options: { redirectTo: dashboard } });

    if (result.error) {
      const { code, status } = result.error;
      if (code === "email_exists" || code === "user_already_exists" || code === "identity_already_exists") {
        return response(409, { message: "Email đã có tài khoản. Hãy kiểm tra danh sách Quản lý tài khoản." });
      }
      if (status === 429) return response(429, { message: "Supabase đang giới hạn số lời mời. Vui lòng thử lại sau." });
      if (method === "email") return response(502, { message: "Supabase chưa gửi được email. Anh có thể chọn Tạo liên kết để gửi trực tiếp." });
      return response(502, { message: "Supabase chưa tạo được liên kết mời. Hãy kiểm tra email hoặc thử lại." });
    }
    if (method === "email") return response(200, { email, method });

    const link = result.data && "properties" in result.data ? result.data.properties?.action_link : "";
    const action = new URL(link || "", projectUrl);
    if (action.origin !== new URL(projectUrl).origin || action.pathname !== "/auth/v1/verify"
      || action.searchParams.get("type") !== "invite" || action.searchParams.get("redirect_to") !== dashboard
      || !action.searchParams.get("token")) return response(502, { message: "Liên kết chưa trỏ đúng trang kích hoạt." });
    return response(200, { email, method, link: action.href });
  } catch {
    return response(503, { message: "Không kết nối được dịch vụ mời tài khoản. Vui lòng thử lại." });
  }
});
