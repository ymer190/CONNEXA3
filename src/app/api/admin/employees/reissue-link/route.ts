import { reissueEmployeeFirstAccessLink } from "@/lib/admin/supabase-employee-invite";
import { requirePlatformAdmin } from "@/lib/admin/require-platform-admin";
import { createEmployeeInviteReissuePostHandler } from "@/lib/admin/employee-invite-reissue-handler";

export const runtime = "nodejs";

export const POST = createEmployeeInviteReissuePostHandler({
  authorize: requirePlatformAdmin,
  reissue: reissueEmployeeFirstAccessLink,
});
