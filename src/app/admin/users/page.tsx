'use client';

import { useEffect, useState, useCallback, useMemo } from 'react';
import { Toaster } from 'react-hot-toast';
import notify from '@/lib/notify';
import {
  Plus, Edit, Trash2, Search, X, Shield, Users, Eye, EyeOff,
  RefreshCw, CheckCircle2, AlertTriangle, Mail, Calendar
} from 'lucide-react';
import { getUsers, createUser, updateUser, deleteUser } from '@/lib/actions/user.actions';

type UserData = {
  id: string;
  name?: string | null;
  email?: string | null;
  role: string;
  hasAuth?: boolean;
  createdAt: Date;
};

const ROLE_META: Record<string, { badge: string; card: string; label: string }> = {
  OWNER: {
    badge: 'bg-purple-100 text-purple-700 border-purple-200',
    card: 'bg-purple-50/70 text-purple-800 border-purple-200/70',
    label: 'Owner',
  },
  ADMIN: {
    badge: 'bg-blue-100 text-blue-700 border-blue-200',
    card: 'bg-blue-50/70 text-blue-800 border-blue-200/70',
    label: 'Admin',
  },
  CASHIER: {
    badge: 'bg-teal-100 text-teal-700 border-teal-200',
    card: 'bg-teal-50/70 text-teal-800 border-teal-200/70',
    label: 'Kasir',
  },
  WAREHOUSE: {
    badge: 'bg-emerald-100 text-emerald-700 border-emerald-200',
    card: 'bg-emerald-50/70 text-emerald-800 border-emerald-200/70',
    label: 'Gudang',
  },
  SALES: {
    badge: 'bg-orange-100 text-orange-700 border-orange-200',
    card: 'bg-orange-50/70 text-orange-800 border-orange-200/70',
    label: 'Sales',
  },
  DRIVER: {
    badge: 'bg-slate-100 text-slate-700 border-slate-200',
    card: 'bg-slate-50 text-slate-700 border-slate-200',
    label: 'Driver',
  },
};

const ALL_ROLES = ['OWNER', 'ADMIN', 'CASHIER', 'WAREHOUSE', 'SALES', 'DRIVER'] as const;
const emptyForm = { name: '', email: '', password: '', role: 'SALES' as string };

export default function AdminUsers() {
  const [loading, setLoading] = useState(true);
  const [users, setUsers] = useState<UserData[]>([]);
  const [search, setSearch] = useState('');
  const [roleFilter, setRoleFilter] = useState<string>('ALL');
  const [modalOpen, setModalOpen] = useState(false);
  const [editId, setEditId] = useState<string | null>(null);
  const [form, setForm] = useState<any>(emptyForm);
  const [showPassword, setShowPassword] = useState(false);
  const [saving, setSaving] = useState(false);
  const [deleteTarget, setDeleteTarget] = useState<UserData | null>(null);

  const load = useCallback(async () => {
    setLoading(true);
    try {
      const data = await getUsers();
      setUsers(data as UserData[]);
    } catch (err: any) {
      notify.error(err?.message || 'Gagal memuat daftar user');
    } finally {
      setLoading(false);
    }
  }, []);

  useEffect(() => { load(); }, [load]);

  const filtered = useMemo(() => {
    const q = search.trim().toLowerCase();
    return users.filter(u => {
      if (roleFilter !== 'ALL' && (u.role || '').toUpperCase() !== roleFilter) return false;
      if (!q) return true;
      return (
        (u.name || '').toLowerCase().includes(q) ||
        (u.email || '').toLowerCase().includes(q) ||
        (u.role || '').toLowerCase().includes(q)
      );
    });
  }, [users, search, roleFilter]);

  const openAdd = () => {
    setEditId(null);
    setForm(emptyForm);
    setShowPassword(false);
    setModalOpen(true);
  };

  const openEdit = (u: UserData) => {
    setEditId(u.id);
    setForm({ name: u.name || '', email: u.email || '', password: '', role: (u.role || 'SALES').toUpperCase() });
    setShowPassword(false);
    setModalOpen(true);
  };

  const handleSave = async () => {
    if (!form.name?.trim() || !form.email?.trim()) {
      notify.error('Nama dan email wajib diisi');
      return;
    }
    if (!editId && !form.password) {
      notify.error('Password wajib diisi untuk user baru');
      return;
    }
    if (form.password && form.password.length < 6) {
      notify.error('Password minimal 6 karakter');
      return;
    }
    setSaving(true);
    const result = editId
      ? await updateUser(editId, {
          name: form.name,
          email: form.email,
          role: form.role,
          ...(form.password ? { password: form.password } : {}),
        })
      : await createUser({
          name: form.name,
          email: form.email,
          password: form.password,
          role: form.role,
        });

    if (result.success) {
      notify.success(editId ? 'User berhasil diperbarui' : 'User baru berhasil dibuat');
      setModalOpen(false);
      await load();
    } else {
      notify.error(result.error || 'Gagal menyimpan user');
    }
    setSaving(false);
  };

  const handleDelete = async (id: string) => {
    const result = await deleteUser(id);
    if (result.success) {
      notify.success('User berhasil dihapus');
      setDeleteTarget(null);
      await load();
    } else {
      notify.error(result.error || 'Gagal menghapus user');
    }
  };

  return (
    <>
      <Toaster />
      <div className="min-h-screen bg-slate-50/80 p-3 sm:p-5 lg:p-6">
        <div className="max-w-6xl mx-auto space-y-4 sm:space-y-5">
          {/* Header */}
          <div className="bg-white rounded-2xl border border-slate-200/80 shadow-2xs p-4 sm:p-5 flex flex-col sm:flex-row sm:items-center justify-between gap-3.5">
            <div className="flex items-center gap-3">
              <div className="w-11 h-11 rounded-2xl bg-blue-600 text-white flex items-center justify-center shrink-0 shadow-xs">
                <Users size={20} />
              </div>
              <div>
                <h1 className="text-lg sm:text-xl font-extrabold text-slate-900 tracking-tight">
                  Manajemen User &amp; Akses
                </h1>
                <p className="text-xs text-slate-500 mt-0.5 tabular-nums">
                  {users.length} akun terdaftar · Sinkron dengan Supabase Auth
                </p>
              </div>
            </div>
            <div className="flex items-center gap-2 w-full sm:w-auto">
              <button
                type="button"
                onClick={load}
                disabled={loading}
                className="px-3 py-2.5 rounded-xl border border-slate-200 bg-white hover:bg-slate-50 text-slate-600 text-xs font-bold inline-flex items-center justify-center gap-1.5 transition-colors disabled:opacity-50"
                title="Muat ulang daftar user"
              >
                <RefreshCw size={14} className={loading ? 'animate-spin' : ''} />
                <span className="hidden sm:inline">Segarkan</span>
              </button>
              <button
                type="button"
                onClick={openAdd}
                className="flex-1 sm:flex-none flex items-center justify-center gap-2 bg-blue-600 hover:bg-blue-700 text-white px-4 py-2.5 rounded-xl text-xs sm:text-sm font-bold shadow-xs transition-all active:scale-95"
              >
                <Plus size={16} /> Tambah User
              </button>
            </div>
          </div>

          {/* Role Filter Cards */}
          <div className="grid grid-cols-3 sm:grid-cols-4 lg:grid-cols-7 gap-2">
            <button
              type="button"
              onClick={() => setRoleFilter('ALL')}
              className={`rounded-xl p-2.5 text-left border transition-all ${
                roleFilter === 'ALL'
                  ? 'bg-slate-900 text-white border-slate-900 shadow-xs'
                  : 'bg-white text-slate-700 border-slate-200/80 hover:border-slate-300'
              }`}
            >
              <p className="text-[11px] font-bold uppercase tracking-wider opacity-80">Semua</p>
              <p className="text-lg font-extrabold tabular-nums mt-0.5">{users.length}</p>
            </button>
            {ALL_ROLES.map(role => {
              const meta = ROLE_META[role];
              const count = users.filter(u => (u.role || '').toUpperCase() === role).length;
              const active = roleFilter === role;
              return (
                <button
                  key={role}
                  type="button"
                  onClick={() => setRoleFilter(active ? 'ALL' : role)}
                  className={`rounded-xl p-2.5 text-left border transition-all ${
                    active
                      ? 'ring-2 ring-blue-500 ring-offset-1 ' + meta.card
                      : meta.card + ' hover:opacity-90'
                  }`}
                >
                  <p className="text-[11px] font-bold uppercase tracking-wider truncate">{meta.label}</p>
                  <p className="text-lg font-extrabold tabular-nums mt-0.5">{count}</p>
                </button>
              );
            })}
          </div>

          {/* Search Toolbar */}
          <div className="bg-white rounded-2xl border border-slate-200/80 shadow-2xs p-3 flex flex-col sm:flex-row sm:items-center gap-2.5">
            <div className="relative flex-1">
              <Search size={15} className="absolute left-3.5 top-1/2 -translate-y-1/2 text-slate-400" />
              <input
                value={search}
                onChange={e => setSearch(e.target.value)}
                placeholder="Cari nama, email, atau role..."
                className="w-full pl-10 pr-9 py-2.5 text-sm bg-slate-50 border border-slate-200 rounded-xl focus:bg-white focus:outline-none focus:ring-2 focus:ring-blue-500 transition-all"
              />
              {search && (
                <button
                  type="button"
                  onClick={() => setSearch('')}
                  className="absolute right-2.5 top-1/2 -translate-y-1/2 p-1 text-slate-400 hover:text-slate-600 rounded-lg"
                >
                  <X size={14} />
                </button>
              )}
            </div>
            <div className="text-xs text-slate-500 font-semibold px-1 tabular-nums shrink-0">
              Menampilkan {filtered.length} dari {users.length} user
            </div>
          </div>

          {/* Content: Loading / Empty / Mobile Cards / Desktop Table */}
          {loading ? (
            <div className="bg-white rounded-2xl border border-slate-200/80 p-16 flex flex-col items-center justify-center gap-3">
              <div className="animate-spin rounded-full h-8 w-8 border-2 border-slate-200 border-t-blue-600" />
              <p className="text-xs font-semibold text-slate-500">Memuat daftar user...</p>
            </div>
          ) : filtered.length === 0 ? (
            <div className="bg-white rounded-2xl border border-slate-200/80 p-12 text-center">
              <Shield size={28} className="mx-auto text-slate-300 mb-2" />
              <p className="text-sm font-bold text-slate-700">Tidak ada user yang cocok</p>
              <p className="text-xs text-slate-400 mt-1">
                Coba ubah kata kunci pencarian atau pilih filter role lainnya.
              </p>
            </div>
          ) : (
            <>
              {/* Mobile Card List (< md) */}
              <div className="md:hidden space-y-2.5">
                {filtered.map(u => {
                  const roleKey = (u.role || 'STAFF').toUpperCase();
                  const meta = ROLE_META[roleKey];
                  return (
                    <div
                      key={u.id}
                      className="bg-white rounded-2xl border border-slate-200/80 p-4 shadow-2xs space-y-3"
                    >
                      <div className="flex items-start gap-3">
                        <div className="w-10 h-10 bg-gradient-to-br from-blue-500 to-indigo-600 rounded-xl flex items-center justify-center text-white font-extrabold text-sm shrink-0">
                          {(u.name || u.email || 'U').charAt(0).toUpperCase()}
                        </div>
                        <div className="min-w-0 flex-1">
                          <p className="font-bold text-slate-900 text-sm truncate">
                            {u.name || 'Unnamed'}
                          </p>
                          <p className="text-xs text-slate-500 truncate flex items-center gap-1 mt-0.5">
                            <Mail size={11} className="shrink-0 text-slate-400" />
                            <span className="truncate">{u.email || '-'}</span>
                          </p>
                        </div>
                      </div>

                      <div className="flex flex-wrap items-center justify-between gap-2 pt-1">
                        <div className="flex flex-wrap items-center gap-1.5">
                          <span
                            className={`px-2.5 py-1 rounded-lg text-[11px] font-bold border ${
                              meta?.badge || 'bg-slate-100 text-slate-600 border-slate-200'
                            }`}
                          >
                            {roleKey}
                          </span>
                          {u.hasAuth === false ? (
                            <span className="px-2 py-0.5 rounded-lg text-[10px] font-bold bg-amber-50 text-amber-700 border border-amber-200 inline-flex items-center gap-1">
                              <AlertTriangle size={10} /> Tanpa Auth
                            </span>
                          ) : (
                            <span className="px-2 py-0.5 rounded-lg text-[10px] font-bold bg-emerald-50 text-emerald-700 border border-emerald-200 inline-flex items-center gap-1">
                              <CheckCircle2 size={10} /> Login Aktif
                            </span>
                          )}
                        </div>
                        <span className="text-[11px] text-slate-400 inline-flex items-center gap-1 tabular-nums">
                          <Calendar size={11} />
                          {new Date(u.createdAt).toLocaleDateString('id-ID')}
                        </span>
                      </div>

                      <div className="grid grid-cols-2 gap-2 pt-2 border-t border-slate-100">
                        <button
                          type="button"
                          onClick={() => openEdit(u)}
                          className="py-2 px-3 rounded-xl bg-blue-50 hover:bg-blue-100 text-blue-700 text-xs font-bold inline-flex items-center justify-center gap-1.5 transition-colors"
                        >
                          <Edit size={13} /> Edit
                        </button>
                        <button
                          type="button"
                          onClick={() => setDeleteTarget(u)}
                          className="py-2 px-3 rounded-xl bg-rose-50 hover:bg-rose-100 text-rose-600 text-xs font-bold inline-flex items-center justify-center gap-1.5 transition-colors"
                        >
                          <Trash2 size={13} /> Hapus
                        </button>
                      </div>
                    </div>
                  );
                })}
              </div>

              {/* Desktop Table (>= md) */}
              <div className="hidden md:block bg-white rounded-2xl border border-slate-200/80 shadow-2xs overflow-hidden">
                <table className="w-full text-sm">
                  <thead>
                    <tr className="bg-slate-50/80 border-b border-slate-200/80">
                      <th className="text-left px-4 py-3 text-[11px] font-bold text-slate-500 uppercase tracking-wider">User</th>
                      <th className="text-left px-4 py-3 text-[11px] font-bold text-slate-500 uppercase tracking-wider">Role</th>
                      <th className="text-left px-4 py-3 text-[11px] font-bold text-slate-500 uppercase tracking-wider">Status Login</th>
                      <th className="text-left px-4 py-3 text-[11px] font-bold text-slate-500 uppercase tracking-wider">Bergabung</th>
                      <th className="text-right px-4 py-3 text-[11px] font-bold text-slate-500 uppercase tracking-wider">Aksi</th>
                    </tr>
                  </thead>
                  <tbody className="divide-y divide-slate-100">
                    {filtered.map(u => {
                      const roleKey = (u.role || 'STAFF').toUpperCase();
                      const meta = ROLE_META[roleKey];
                      return (
                        <tr key={u.id} className="hover:bg-slate-50/70 transition-colors">
                          <td className="px-4 py-3">
                            <div className="flex items-center gap-3 min-w-0">
                              <div className="w-9 h-9 bg-gradient-to-br from-blue-500 to-indigo-600 rounded-xl flex items-center justify-center text-white font-extrabold text-sm shrink-0">
                                {(u.name || u.email || 'U').charAt(0).toUpperCase()}
                              </div>
                              <div className="min-w-0">
                                <p className="font-bold text-slate-800 truncate">{u.name || 'Unnamed'}</p>
                                <p className="text-xs text-slate-400 truncate">{u.email || '-'}</p>
                              </div>
                            </div>
                          </td>
                          <td className="px-4 py-3">
                            <span
                              className={`px-2.5 py-1 rounded-lg text-xs font-bold border ${
                                meta?.badge || 'bg-slate-100 text-slate-600 border-slate-200'
                              }`}
                            >
                              {roleKey}
                            </span>
                          </td>
                          <td className="px-4 py-3">
                            {u.hasAuth === false ? (
                              <span className="px-2.5 py-1 rounded-lg text-xs font-bold bg-amber-50 text-amber-700 border border-amber-200 inline-flex items-center gap-1">
                                <AlertTriangle size={12} /> Tanpa Auth
                              </span>
                            ) : (
                              <span className="px-2.5 py-1 rounded-lg text-xs font-bold bg-emerald-50 text-emerald-700 border border-emerald-200 inline-flex items-center gap-1">
                                <CheckCircle2 size={12} /> Login Aktif
                              </span>
                            )}
                          </td>
                          <td className="px-4 py-3 text-xs text-slate-500 tabular-nums">
                            {new Date(u.createdAt).toLocaleDateString('id-ID', {
                              day: '2-digit',
                              month: 'short',
                              year: 'numeric',
                            })}
                          </td>
                          <td className="px-4 py-3">
                            <div className="flex items-center gap-1.5 justify-end">
                              <button
                                type="button"
                                onClick={() => openEdit(u)}
                                className="px-2.5 py-1.5 bg-blue-50 text-blue-700 rounded-lg hover:bg-blue-100 text-xs font-bold inline-flex items-center gap-1 transition-colors"
                              >
                                <Edit size={13} /> Edit
                              </button>
                              <button
                                type="button"
                                onClick={() => setDeleteTarget(u)}
                                className="px-2.5 py-1.5 bg-rose-50 text-rose-600 rounded-lg hover:bg-rose-100 text-xs font-bold inline-flex items-center gap-1 transition-colors"
                              >
                                <Trash2 size={13} /> Hapus
                              </button>
                            </div>
                          </td>
                        </tr>
                      );
                    })}
                  </tbody>
                </table>
              </div>
            </>
          )}
        </div>
      </div>

      {/* Add/Edit Modal */}
      {modalOpen && (
        <div className="fixed inset-0 z-50 flex items-end sm:items-center justify-center p-0 sm:p-4">
          <div className="absolute inset-0 bg-slate-950/50 backdrop-blur-xs" onClick={() => setModalOpen(false)} />
          <div className="relative bg-white rounded-t-3xl sm:rounded-2xl shadow-2xl w-full sm:max-w-md p-5 sm:p-6 max-h-[90dvh] overflow-y-auto">
            <div className="flex items-center justify-between mb-5">
              <div>
                <h2 className="text-lg font-extrabold text-slate-900">
                  {editId ? 'Edit User' : 'Tambah User Baru'}
                </h2>
                <p className="text-xs text-slate-500 mt-0.5">
                  {editId ? 'Perbarui data akun dan kredensial login.' : 'Akun otomatis aktif dan bisa langsung login.'}
                </p>
              </div>
              <button
                type="button"
                onClick={() => setModalOpen(false)}
                className="p-1.5 rounded-xl hover:bg-slate-100 text-slate-500"
              >
                <X size={18} />
              </button>
            </div>

            <div className="space-y-3.5">
              <div>
                <label className="block text-xs font-bold text-slate-700 mb-1">Nama Lengkap *</label>
                <input
                  type="text"
                  value={form.name || ''}
                  onChange={e => setForm((p: any) => ({ ...p, name: e.target.value }))}
                  placeholder="Contoh: Budi Santoso"
                  className="w-full px-3.5 py-2.5 text-sm border border-slate-200 rounded-xl bg-slate-50 focus:bg-white focus:outline-none focus:ring-2 focus:ring-blue-500"
                />
              </div>
              <div>
                <label className="block text-xs font-bold text-slate-700 mb-1">Email Login *</label>
                <input
                  type="email"
                  value={form.email || ''}
                  onChange={e => setForm((p: any) => ({ ...p, email: e.target.value }))}
                  placeholder="user@atayatoko.com"
                  className="w-full px-3.5 py-2.5 text-sm border border-slate-200 rounded-xl bg-slate-50 focus:bg-white focus:outline-none focus:ring-2 focus:ring-blue-500"
                />
              </div>
              <div>
                <label className="block text-xs font-bold text-slate-700 mb-1">
                  {editId ? 'Password Baru (kosongkan jika tidak diubah)' : 'Password *'}
                </label>
                <div className="relative">
                  <input
                    type={showPassword ? 'text' : 'password'}
                    value={form.password || ''}
                    onChange={e => setForm((p: any) => ({ ...p, password: e.target.value }))}
                    placeholder="Minimal 6 karakter"
                    className="w-full pl-3.5 pr-10 py-2.5 text-sm border border-slate-200 rounded-xl bg-slate-50 focus:bg-white focus:outline-none focus:ring-2 focus:ring-blue-500"
                  />
                  <button
                    type="button"
                    onClick={() => setShowPassword(v => !v)}
                    className="absolute right-2.5 top-1/2 -translate-y-1/2 p-1.5 text-slate-400 hover:text-slate-700 rounded-lg"
                    title={showPassword ? 'Sembunyikan password' : 'Lihat password'}
                  >
                    {showPassword ? <EyeOff size={16} /> : <Eye size={16} />}
                  </button>
                </div>
              </div>
              <div>
                <label className="block text-xs font-bold text-slate-700 mb-1">Role / Hak Akses *</label>
                <select
                  value={form.role}
                  onChange={e => setForm((p: any) => ({ ...p, role: e.target.value }))}
                  className="w-full px-3.5 py-2.5 text-sm border border-slate-200 rounded-xl bg-slate-50 focus:bg-white focus:outline-none focus:ring-2 focus:ring-blue-500 font-semibold"
                >
                  {ALL_ROLES.map(r => (
                    <option key={r} value={r}>
                      {r} ({ROLE_META[r].label})
                    </option>
                  ))}
                </select>
              </div>
            </div>

            <div className="flex gap-2.5 mt-6">
              <button
                type="button"
                onClick={() => setModalOpen(false)}
                className="flex-1 py-2.5 rounded-xl border border-slate-200 text-sm font-bold text-slate-600 hover:bg-slate-50"
              >
                Batal
              </button>
              <button
                type="button"
                onClick={handleSave}
                disabled={saving}
                className="flex-1 py-2.5 rounded-xl bg-blue-600 text-white text-sm font-bold hover:bg-blue-700 disabled:opacity-50"
              >
                {saving ? 'Menyimpan...' : 'Simpan User'}
              </button>
            </div>
          </div>
        </div>
      )}

      {/* Delete Confirm */}
      {deleteTarget && (
        <div className="fixed inset-0 z-50 flex items-center justify-center p-4">
          <div className="absolute inset-0 bg-slate-950/50 backdrop-blur-xs" onClick={() => setDeleteTarget(null)} />
          <div className="relative bg-white rounded-2xl shadow-2xl w-full max-w-sm p-6 text-center">
            <div className="w-12 h-12 bg-rose-100 rounded-2xl flex items-center justify-center mx-auto mb-3.5">
              <Trash2 size={22} className="text-rose-600" />
            </div>
            <h2 className="text-base font-extrabold text-slate-900">Hapus User Ini?</h2>
            <p className="text-xs text-slate-500 mt-1 mb-5">
              Akun <span className="font-bold text-slate-700">{deleteTarget.name || deleteTarget.email}</span> akan dihapus dari daftar &amp; sistem login.
            </p>
            <div className="flex gap-2.5">
              <button
                type="button"
                onClick={() => setDeleteTarget(null)}
                className="flex-1 py-2.5 rounded-xl border border-slate-200 text-sm font-bold text-slate-600 hover:bg-slate-50"
              >
                Batal
              </button>
              <button
                type="button"
                onClick={() => handleDelete(deleteTarget.id)}
                className="flex-1 py-2.5 rounded-xl bg-rose-600 text-white text-sm font-bold hover:bg-rose-700"
              >
                Ya, Hapus
              </button>
            </div>
          </div>
        </div>
      )}
    </>
  );
}
