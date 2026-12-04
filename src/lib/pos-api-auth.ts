import { NextResponse } from 'next/server';
import { ActionAuthError, requireStaff } from '@/lib/actions/session';
import type { AdminIdentity } from '@/lib/actions/guard';

export type PosAuthResult =
  | { ok: true; token: string; identity: AdminIdentity }
  | { ok: false; response: NextResponse };

/**
 * Ekstrak Bearer token dari header Authorization dan verifikasi sebagai staff/admin.
 */
export async function authenticatePosRequest(req: Request): Promise<PosAuthResult> {
  const authHeader = req.headers.get('authorization') || req.headers.get('Authorization') || '';
  const match = authHeader.match(/^Bearer\s+(.+)$/i);
  const token = match?.[1]?.trim() || null;

  if (!token) {
    return {
      ok: false,
      response: NextResponse.json(
        { error: 'Token otorisasi diperlukan (Authorization: Bearer <token>)' },
        { status: 401 }
      ),
    };
  }

  try {
    const identity = await requireStaff(token);
    return { ok: true, token, identity };
  } catch (err) {
    if (err instanceof ActionAuthError) {
      const status = err.code === 'FORBIDDEN' ? 403 : 401;
      return {
        ok: false,
        response: NextResponse.json({ error: err.message, code: err.code }, { status }),
      };
    }
    return {
      ok: false,
      response: NextResponse.json({ error: 'Gagal memverifikasi sesi kasir' }, { status: 401 }),
    };
  }
}

