'use server'

import { requireAdmin } from '@/lib/actions/session';
import { supabaseAdmin } from '@/lib/supabase';
import { revalidatePath } from 'next/cache';

export async function getUsers() {
  // Direktori pengguna hanya untuk admin (sama seperti policy RLS `admin_all`).
  await requireAdmin();
  try {
    const [{ data: dbRows, error }, { data: authList }] = await Promise.all([
      supabaseAdmin.from('users').select('*').order('created_at', { ascending: false }),
      supabaseAdmin.auth.admin.listUsers({ perPage: 1000 }),
    ]);

    if (error) throw error;

    const authUsers = authList?.users || [];
    const authById = new Map<string, any>();
    const authByEmail = new Map<string, any>();
    for (const au of authUsers) {
      authById.set(au.id, au);
      if (au.email) authByEmail.set(au.email.toLowerCase(), au);
    }

    const seenIds = new Set<string>();
    const seenEmails = new Set<string>();
    const merged: any[] = [];

    for (const u of dbRows || []) {
      const raw = u.raw_data || {};
      const email = String(u.email || raw.email || '').trim();
      const emailKey = email.toLowerCase();
      const linkedAuth = authById.get(u.id) || (emailKey ? authByEmail.get(emailKey) : null);

      seenIds.add(u.id);
      if (linkedAuth?.id) seenIds.add(linkedAuth.id);
      if (emailKey) seenEmails.add(emailKey);

      merged.push({
        id: u.id,
        name: u.name || raw.name || raw.displayName || linkedAuth?.user_metadata?.full_name || email.split('@')[0] || 'User',
        email,
        role: String(u.role || raw.role || linkedAuth?.app_metadata?.role || 'STAFF').toUpperCase(),
        hasAuth: Boolean(linkedAuth),
        createdAt: u.created_at ? new Date(u.created_at) : new Date(),
      });
    }

    // Sertakan akun yang ada di Supabase Auth tetapi belum punya baris di tabel `users`
    for (const au of authUsers) {
      const email = String(au.email || '').trim();
      const emailKey = email.toLowerCase();
      if (seenIds.has(au.id) || (emailKey && seenEmails.has(emailKey))) continue;

      merged.push({
        id: au.id,
        name: au.user_metadata?.full_name || email.split('@')[0] || 'User',
        email,
        role: String(au.app_metadata?.role || au.user_metadata?.role || 'CUSTOMER').toUpperCase(),
        hasAuth: true,
        createdAt: au.created_at ? new Date(au.created_at) : new Date(),
      });
    }

    return merged;
  } catch (error) {
    console.error('Failed to fetch users:', error);
    return [];
  }
}

export async function createUser(data: {
  name: string;
  email: string;
  password: string;
  role: 'OWNER' | 'ADMIN' | 'WAREHOUSE' | 'SALES' | 'DRIVER' | 'CASHIER' | 'SUPER_ADMIN';
}) {
  await requireAdmin();
  try {
    const cleanEmail = data.email.trim().toLowerCase();
    const cleanName = data.name.trim();

    const { data: authData, error: authError } = await supabaseAdmin.auth.admin.createUser({
      email: cleanEmail,
      password: data.password,
      user_metadata: { full_name: cleanName, role: data.role },
      app_metadata: { role: data.role },
      email_confirm: true,
    }) as any;

    if (authError || !authData?.user?.id) {
      return {
        success: false,
        error: authError?.message || 'Gagal mendaftarkan akun login Supabase Auth',
      };
    }

    const authId = authData.user.id;
    const now = new Date().toISOString();

    // Bersihkan baris lama dengan email sama (jika ada sisa fallback lama) agar tidak bentrok
    await supabaseAdmin.from('users').delete().ilike('email', cleanEmail).neq('id', authId);

    const { error: upsertError } = await supabaseAdmin.from('users').upsert({
      id: authId,
      name: cleanName,
      email: cleanEmail,
      role: data.role,
      raw_data: { name: cleanName, email: cleanEmail, role: data.role, createdAt: now },
      created_at: now,
      updated_at: now,
    });

    if (upsertError) {
      return {
        success: false,
        error: `Akun login dibuat, tetapi gagal menyimpan ke tabel users: ${upsertError.message}`,
      };
    }

    revalidatePath('/admin/users');
    return {
      success: true,
      data: {
        id: authId,
        name: cleanName,
        email: cleanEmail,
        role: data.role,
      },
    };
  } catch (error: any) {
    console.error('Failed to create user:', error);
    return { success: false, error: error?.message || 'Gagal membuat user' };
  }
}

export async function updateUser(id: string, data: {
  name?: string;
  email?: string;
  password?: string;
  role?: string;
}) {
  await requireAdmin();
  try {
    const now = new Date().toISOString();
    const cleanEmail = data.email?.trim().toLowerCase();
    const cleanName = data.name?.trim();

    // Sinkronkan password, email, dan role ke Supabase Auth jika ID adalah UUID Auth
    const authPayload: Record<string, any> = {};
    if (cleanEmail) {
      authPayload.email = cleanEmail;
      authPayload.email_confirm = true;
    }
    if (data.password && data.password.trim().length > 0) {
      authPayload.password = data.password;
    }
    if (cleanName || data.role) {
      authPayload.user_metadata = {
        ...(cleanName ? { full_name: cleanName } : {}),
        ...(data.role ? { role: data.role } : {}),
      };
    }
    if (data.role) {
      authPayload.app_metadata = { role: data.role };
    }

    if (Object.keys(authPayload).length > 0) {
      const { error: authErr } = await supabaseAdmin.auth.admin.updateUserById(id, authPayload);
      if (authErr && !String(authErr.message || '').toLowerCase().includes('user not found')) {
        return { success: false, error: authErr.message || 'Gagal memperbarui kredensial Auth' };
      }
    }

    const { data: existing } = await supabaseAdmin
      .from('users')
      .select('raw_data, name, email, role, created_at')
      .eq('id', id)
      .maybeSingle();

    const mergedRaw = {
      ...(existing?.raw_data || {}),
      ...(cleanName ? { name: cleanName } : {}),
      ...(cleanEmail ? { email: cleanEmail } : {}),
      ...(data.role ? { role: data.role } : {}),
      updatedAt: now,
    };

    const { error } = await supabaseAdmin.from('users').upsert({
      id,
      name: cleanName || existing?.name || cleanEmail || 'User',
      email: cleanEmail || existing?.email || '',
      role: data.role || existing?.role || 'STAFF',
      raw_data: mergedRaw,
      created_at: existing?.created_at || now,
      updated_at: now,
    });
    if (error) throw error;

    revalidatePath('/admin/users');
    return { success: true, data: { id, ...data } };
  } catch (error: any) {
    console.error('Failed to update user:', error);
    return { success: false, error: error?.message || 'Gagal mengupdate user' };
  }
}

export async function deleteUser(id: string) {
  await requireAdmin();
  try {
    await supabaseAdmin.auth.admin.deleteUser(id).catch(() => {});
    const { error } = await supabaseAdmin.from('users').delete().eq('id', id);
    if (error) throw error;

    revalidatePath('/admin/users');
    return { success: true };
  } catch (error: any) {
    return { success: false, error: error?.message || 'Gagal menghapus user' };
  }
}
