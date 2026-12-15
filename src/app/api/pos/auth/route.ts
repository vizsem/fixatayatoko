import { NextResponse } from 'next/server';
import { supabase } from '@/lib/supabase';
import { ActionAuthError, requireStaff } from '@/lib/actions/session';

/**
 * POST /api/pos/auth
 * Autentikasi akun kasir/admin untuk aplikasi desktop Flutter Windows.
 * Body: { email: string, password: string }
 */
export async function POST(req: Request) {
  try {
    const body = await req.json();
    const email = String(body?.email || '').trim();
    const password = String(body?.password || '');

    if (!email || !password) {
      return NextResponse.json(
        { error: 'Email dan password wajib diisi' },
        { status: 400 }
      );
    }

    const { data, error } = await supabase.auth.signInWithPassword({ email, password });
    if (error || !data.session?.access_token) {
      return NextResponse.json(
        { error: error?.message || 'Email atau password salah' },
        { status: 401 }
      );
    }

    try {
      const identity = await requireStaff(data.session.access_token);
      return NextResponse.json({
        ok: true,
        token: data.session.access_token,
        refreshToken: data.session.refresh_token || null,
        expiresAt: data.session.expires_at
          ? new Date(data.session.expires_at * 1000).toISOString()
          : null,
        user: {
          id: identity.userId,
          email: identity.email || email,
          role: identity.role,
        },
      });
    } catch (authErr) {
      if (authErr instanceof ActionAuthError) {
        return NextResponse.json(
          { error: 'Akun tidak memiliki izin akses kasir/staf', code: authErr.code },
          { status: 403 }
        );
      }
      throw authErr;
    }
  } catch (err: any) {
    return NextResponse.json(
      { error: err?.message || 'Gagal memproses login POS' },
      { status: 500 }
    );
  }
}

/**
 * PUT /api/pos/auth
 * Memperbarui access_token yang kedaluwarsa menggunakan refreshToken Supabase.
 * Body: { refreshToken: string }
 */
export async function PUT(req: Request) {
  try {
    const body = await req.json();
    const refreshToken = String(body?.refreshToken || '').trim();
    if (!refreshToken) {
      return NextResponse.json({ error: 'refreshToken wajib diisi' }, { status: 400 });
    }

    const { data, error } = await supabase.auth.refreshSession({ refresh_token: refreshToken });
    if (error || !data.session?.access_token) {
      return NextResponse.json(
        { error: error?.message || 'Sesi refresh tidak valid, silakan login ulang' },
        { status: 401 }
      );
    }

    try {
      const identity = await requireStaff(data.session.access_token);
      return NextResponse.json({
        ok: true,
        token: data.session.access_token,
        refreshToken: data.session.refresh_token || refreshToken,
        expiresAt: data.session.expires_at
          ? new Date(data.session.expires_at * 1000).toISOString()
          : null,
        user: {
          id: identity.userId,
          email: identity.email || '',
          role: identity.role,
        },
      });
    } catch (authErr) {
      if (authErr instanceof ActionAuthError) {
        return NextResponse.json(
          { error: 'Akun tidak memiliki izin akses kasir/staf', code: authErr.code },
          { status: 403 }
        );
      }
      throw authErr;
    }
  } catch (err: any) {
    return NextResponse.json(
      { error: err?.message || 'Gagal memperbarui sesi' },
      { status: 500 }
    );
  }
}

