'use client';

import { useEffect, useState, useCallback, useMemo } from 'react';
import { useRouter } from 'next/navigation';
import Link from 'next/link';
import useAdminAuth from '@/lib/hooks/useAdminAuth';
import {
  Grid, Plus, Search, Edit, Trash2, Package, ChevronRight, X, Download,
  Layers, Save, Activity, RefreshCw, Zap, CheckCircle2, Sparkles,
  AlertTriangle, Filter, ExternalLink, HelpCircle, ArrowUp, ArrowDown, Sliders, Eye, FolderInput
} from 'lucide-react';
import * as XLSX from 'xlsx';
import notify from '@/lib/notify';
import { Toaster } from 'react-hot-toast';
import * as Sentry from '@sentry/nextjs';
import { InventorySkeleton } from '@/components/admin/InventorySkeleton';
import { supabase } from '@/lib/supabase';
import { sbDeleteDoc, sbGetDocs, sbInsertDoc, sbUpdateDoc } from '@/lib/supabase-helpers';
import {
  syncMarketplaceCategories,
  autoClassifyProductsAction,
  bulkMoveCategoryAction,
  renameCategoryAction
} from '@/lib/actions/product.actions';
import { MARKETPLACE_CATEGORIES } from '@/lib/marketplace-categories';
import { formatProductName, cleanCategoryName } from '@/lib/format';

type Category = {
  id: string;
  name: string;
  slug: string;
  code?: string;
  icon?: string;
  group?: string;
  shopeeKat?: 'A' | 'B' | 'C' | 'D' | 'E' | 'X';
  shopeeStarAdmin?: number;
  shopeeMallAdmin?: number;
  tiktokGroup?: string;
  tiktokKomisi?: number;
  isMarketplace?: boolean;
  description?: string;
  productCount: number;
  createdAt: any;
  sort_order?: number;
  show_on_homepage?: boolean;
};

type CategoryProductItem = {
  id: string;
  name: string;
  sku: string;
  price: number;
  costPrice: number;
  stock: number;
  unit: string;
};

export default function AdminCategories() {
  const router = useRouter();
  const [loading, setLoading] = useState(true);
  const [categories, setCategories] = useState<Category[]>([]);
  const [productsByCategory, setProductsByCategory] = useState<Record<string, CategoryProductItem[]>>({});
  const [detailCategory, setDetailCategory] = useState<Category | null>(null);
  const [detailSearch, setDetailSearch] = useState('');
  const [selectedDetailIds, setSelectedDetailIds] = useState<string[]>([]);
  const [moveTargetCategory, setMoveTargetCategory] = useState('');
  const [isMovingProducts, setIsMovingProducts] = useState(false);
  const [searchTerm, setSearchTerm] = useState('');
  const [selectedGroup, setSelectedGroup] = useState<string>('all');
  const [showModal, setShowModal] = useState(false);
  const [editId, setEditId] = useState<string | null>(null);
  const [isSaving, setIsSaving] = useState(false);

  // Sync state
  const [isSyncing, setIsSyncing] = useState(false);

  // Auto-classification modal state
  const [showAutoModal, setShowAutoModal] = useState(false);
  const [autoScope, setAutoScope] = useState<'generic' | 'all'>('generic');
  const [isClassifying, setIsClassifying] = useState(false);
  const [classifyResult, setClassifyResult] = useState<{
    scanned: number;
    updated: number;
    skipped: number;
    categoryStats: Record<string, number>;
  } | null>(null);

  // Form State
  const [formData, setFormData] = useState({
    name: '',
    description: '',
    code: '',
    icon: '📦',
    group: 'makanan',
    shopeeKat: 'B' as 'A' | 'B' | 'C' | 'D' | 'E' | 'X',
    shopeeStarAdmin: 9.0,
    tiktokGroup: '1',
    tiktokKomisi: 5.25,
    sort_order: 999,
    show_on_homepage: true,
  });

  const fetchData = useCallback(async () => {
    try {
      setLoading(true);
      const catSnap = await sbGetDocs({ table: 'categories' });

      // Hitung jumlah produk AKTIF per kategori secara efisien sekaligus simpan daftar ringkas produknya
      const countMap: Record<string, number> = {};
      const prodMap: Record<string, CategoryProductItem[]> = {};
      const seenPerKey: Record<string, Set<string>> = {};
      try {
        let from = 0;
        const pageSize = 1000;
        while (true) {
          const { data: prods, error: pErr } = await supabase
            .from('products')
            .select('id, name, sku, price, cost_price, stock, unit, category, raw_data, is_active')
            .eq('is_active', true)
            .range(from, from + pageSize - 1);
          if (pErr || !prods || prods.length === 0) break;
          for (const p of prods as any[]) {
            const raw = p.raw_data || {};
            const isArchived =
              raw.isActive === false ||
              raw.isActive === 'false' ||
              raw.status === 'ARCHIVED';
            if (isArchived) continue;

            const c = (p.category || raw.Kategori || raw.kategori || raw.category || '').trim();
            if (c) {
              const item: CategoryProductItem = {
                id: p.id,
                name: String(p.name || raw.Nama || raw.name || '-'),
                sku: String(p.sku || raw.ID || '-'),
                price: Number(p.price ?? raw.priceEcer ?? raw.Ecer ?? 0),
                costPrice: Number(p.cost_price ?? raw.costPrice ?? raw.Modal ?? 0),
                stock: Number(p.stock ?? raw.stock ?? 0),
                unit: String(p.unit || raw.Satuan || 'PCS').toUpperCase(),
              };

              const exactKey = c.toLowerCase();
              const cleanKey = cleanCategoryName(c).toLowerCase();

              const pushToKey = (key: string) => {
                if (!seenPerKey[key]) seenPerKey[key] = new Set();
                if (!seenPerKey[key].has(p.id)) {
                  seenPerKey[key].add(p.id);
                  countMap[key] = (countMap[key] || 0) + 1;
                  if (!prodMap[key]) prodMap[key] = [];
                  prodMap[key].push(item);
                }
              };

              pushToKey(exactKey);
              if (cleanKey !== exactKey) {
                pushToKey(cleanKey);
              }
            }
          }
          if (prods.length < pageSize) break;
          from += pageSize;
        }
      } catch (err) {
        console.warn('Failed to aggregate product counts:', err);
      }

      const categoryList: Category[] = catSnap.docs.map((doc) => {
        const data = doc.data();
        const raw = data.raw_data || {};
        const catName = data.name || raw.name || 'Untitled';
        const exactCount = countMap[catName.toLowerCase()] || countMap[cleanCategoryName(catName).toLowerCase()] || 0;

        // Cek kecocokan di master marketplace jika belum ada di raw_data
        const mpMatch = MARKETPLACE_CATEGORIES.find(
          m => m.name.toLowerCase() === catName.toLowerCase() ||
               (m.code && catName.includes(`(${m.code})`))
        );

        return {
          id: doc.id,
          name: catName,
          slug: data.slug || raw.slug || '',
          code: raw.code || mpMatch?.code || (catName.match(/\((\d+)\)/)?.[1]),
          icon: raw.icon || mpMatch?.icon || '📦',
          group: raw.group || mpMatch?.group || 'makanan',
          shopeeKat: raw.shopeeKat || mpMatch?.shopeeKat || (catName.includes('(820368)') ? 'B' : 'A'),
          shopeeStarAdmin: raw.shopeeStarAdmin ?? mpMatch?.shopeeStarAdmin ?? (catName.includes('(820368)') ? 9.0 : 10.0),
          shopeeMallAdmin: raw.shopeeMallAdmin ?? mpMatch?.shopeeMallAdmin ?? (catName.includes('(820368)') ? 10.2 : 11.7),
          tiktokGroup: raw.tiktokGroup || mpMatch?.tiktokGroup || (catName.includes('(820368)') ? 'B' : '1'),
          tiktokKomisi: raw.tiktokKomisi ?? mpMatch?.tiktokKomisi ?? (catName.includes('(820368)') ? 9.5 : 5.25),
          isMarketplace: Boolean(raw.isMarketplace || mpMatch || raw.code || catName.includes('(')),
          description: data.description || raw.description || mpMatch?.description || '',
          productCount: exactCount,
          createdAt: data.createdAt || raw.createdAt,
          sort_order: raw.sort_order ?? 999,
          show_on_homepage: raw.show_on_homepage !== false,
        };
      });

      setProductsByCategory(prodMap);
      setCategories(categoryList.sort((a, b) => {
        // Sort by show_on_homepage first (shown first), then sort_order, then productCount, then name
        if (a.show_on_homepage !== b.show_on_homepage) return a.show_on_homepage ? -1 : 1;
        const oA = a.sort_order ?? 999;
        const oB = b.sort_order ?? 999;
        if (oA !== oB) return oA - oB;
        return b.productCount - a.productCount || a.name.localeCompare(b.name);
      }));
    } catch (err) {
      Sentry.captureException(err);
      notify.error("Gagal memuat kategori");
    } finally {
      setLoading(false);
    }
  }, []);

  const { authLoading, adminId } = useAdminAuth({ allowedRoles: ['admin'] as any });

  useEffect(() => {
    if (authLoading) return;
    if (adminId) {
      fetchData();
    }
  }, [authLoading, adminId, fetchData]);

  // Handle Sync Marketplace Categories
  const handleSyncMarketplace = async () => {
    try {
      setIsSyncing(true);
      notify.admin.info("Menyinkronkan kategori dengan standar Shopee & TikTok Shop...");
      const res = await syncMarketplaceCategories();
      if (res.success && res.data) {
        notify.admin.success(
          `Kategori marketplace berhasil disinkronkan! (+${res.data.insertedCount} baru, ${res.data.updatedCount} diperbarui)`
        );
        await fetchData();
      } else {
        notify.admin.error(res.error || "Gagal sinkronisasi kategori marketplace");
      }
    } catch (err: any) {
      notify.admin.error(err?.message || "Gagal sinkronisasi");
    } finally {
      setIsSyncing(false);
    }
  };

  // Handle Run Auto-Classification
  const handleRunAutoClassify = async () => {
    try {
      setIsClassifying(true);
      setClassifyResult(null);
      const res = await autoClassifyProductsAction({
        onlyGeneric: autoScope === 'generic'
      });
      if (res.success && res.data) {
        setClassifyResult(res.data);
        notify.admin.success(
          `Penempatan otomatis selesai! ${res.data.updated} produk berhasil dialokasikan ke kategori marketplace.`
        );
        await fetchData();
      } else {
        notify.admin.error(res.error || "Gagal menjalankan klasifikasi otomatis");
      }
    } catch (err: any) {
      notify.admin.error(err?.message || "Terjadi kesalahan");
    } finally {
      setIsClassifying(false);
    }
  };

  const handleSubmit = async (e: React.FormEvent) => {
    e.preventDefault();
    setIsSaving(true);
    const slug = formData.name.toLowerCase().replace(/[^a-z0-9]+/g, '-');

    try {
      if (editId) {
        const oldCategory = categories.find(c => c.id === editId);
        const oldName = oldCategory?.name?.trim();
        const newName = formData.name.trim();

        await sbUpdateDoc('categories', editId, {
          name: newName,
          slug,
          raw_data: {
            ...formData,
            name: newName,
            slug,
            updatedAt: new Date().toISOString()
          },
          updatedAt: new Date().toISOString()
        });

        // Cascade update: Perbarui seluruh produk yang menggunakan nama kategori lama agar POS & Beranda langsung selaras
        if (oldName && oldName.toLowerCase() !== newName.toLowerCase()) {
          try {
            await renameCategoryAction(oldName, newName);
          } catch (cascadeErr) {
            console.error('Error cascading category rename to products:', cascadeErr);
          }
        }
      } else {
        await sbInsertDoc('categories', {
          name: formData.name,
          slug,
          raw_data: {
            ...formData,
            slug,
            createdAt: new Date().toISOString()
          },
          createdAt: new Date().toISOString()
        });
      }
      setFormData({
        name: '',
        description: '',
        code: '',
        icon: '📦',
        group: 'makanan',
        shopeeKat: 'B',
        shopeeStarAdmin: 9.0,
        tiktokGroup: '1',
        tiktokKomisi: 5.25,
        sort_order: 999,
        show_on_homepage: true,
      });
      setEditId(null);
      setShowModal(false);
      fetchData();
      notify.admin.success(editId ? "Kategori diperbarui" : "Kategori dibuat");
    } catch (err) {
      Sentry.captureException(err);
      notify.admin.error("Gagal menyimpan");
    } finally {
      setIsSaving(false);
    }
  };

  const handleDelete = async (id: string, name: string, count: number) => {
    if (count > 0) return notify.admin.error(`Kategori "${name}" masih memiliki ${count} produk terdaftar.`);
    if (!confirm(`Hapus kategori "${name}"?`)) return;
    try {
      await sbDeleteDoc('categories', id);
      setCategories(prev => prev.filter(c => c.id !== id));
      notify.admin.success("Kategori berhasil dihapus");
    } catch (err) {
      Sentry.captureException(err);
      notify.admin.error("Gagal menghapus kategori");
    }
  };

  const handleExport = () => {
    const data = categories.map(c => ({
      Nama: c.name,
      Slug: c.slug,
      'Kode Marketplace': c.code || '-',
      'Shopee Kat': c.shopeeKat || '-',
      'Shopee Admin (%)': c.shopeeStarAdmin ? `${c.shopeeStarAdmin}%` : '-',
      'TikTok Grup': c.tiktokGroup || '-',
      'TikTok Komisi (%)': c.tiktokKomisi ? `${c.tiktokKomisi}%` : '-',
      'Jumlah Produk': c.productCount,
      Deskripsi: c.description
    }));
    const ws = XLSX.utils.json_to_sheet(data);
    const wb = XLSX.utils.book_new();
    XLSX.utils.book_append_sheet(wb, ws, "Kategori Marketplace");
    XLSX.writeFile(wb, "Kategori_Marketplace_Ataya.xlsx");
  };

  const handleUpdateOrder = async (id: string, newOrder: number) => {
    try {
      const { data: existing } = await supabase.from('categories').select('raw_data').eq('id', id).single();
      const raw = existing?.raw_data || {};
      await supabase.from('categories').update({ raw_data: { ...raw, sort_order: newOrder } }).eq('id', id);
      setCategories(prev => prev.map(c => c.id === id ? { ...c, sort_order: newOrder } : c));
    } catch (err) {
      console.error('Failed to update sort order:', err);
    }
  };

  const handleShiftOrder = async (id: string, delta: number) => {
    const target = categories.find(c => c.id === id);
    if (!target) return;
    const current = target.sort_order ?? 999;
    const nextOrder = Math.max(1, current + delta);
    await handleUpdateOrder(id, nextOrder);
  };

  const handleApplyRetailStandardOrder = async () => {
    if (!confirm('Terapkan urutan standar ritel sembako untuk seluruh kategori? Kebutuhan pokok (beras, minyak, gula) akan otomatis diposisikan di urutan terdepan.')) return;
    try {
      notify.admin.info('Menyusun urutan standar ritel sembako...');
      const orderRules = [
        { regex: /beras|minyak|gula|sembako|tepung/i, rank: 1 },
        { regex: /mie|pasta|bihun/i, rank: 2 },
        { regex: /kopi|susu|teh|minuman|drink/i, rank: 3 },
        { regex: /snack|camilan|keripik|biskuit|kue|roti|cokelat|permen/i, rank: 4 },
        { regex: /bumbu|saus|kecap|garam|sambal/i, rank: 5 },
        { regex: /kebersihan|deterjen|sabun|pembersih|cuci/i, rank: 6 },
        { regex: /perawatan|gigi|kulit|kosmetik|popok|shampo/i, rank: 7 },
        { regex: /rokok/i, rank: 8 },
      ];

      const updates: { id: string; sort_order: number }[] = [];
      const updatedCategories = categories.map(cat => {
        const name = cat.name.toLowerCase();
        let rank = 99;
        for (const rule of orderRules) {
          if (rule.regex.test(name)) {
            rank = rule.rank;
            break;
          }
        }
        updates.push({ id: cat.id, sort_order: rank });
        return { ...cat, sort_order: rank };
      });

      for (const u of updates) {
        const { data: existing } = await supabase.from('categories').select('raw_data').eq('id', u.id).single();
        const raw = existing?.raw_data || {};
        await supabase.from('categories').update({ raw_data: { ...raw, sort_order: u.sort_order } }).eq('id', u.id);
      }

      setCategories(updatedCategories.sort((a, b) => (a.sort_order ?? 999) - (b.sort_order ?? 999) || a.name.localeCompare(b.name)));
      notify.admin.success('Urutan standar sembako berhasil diterapkan!');
    } catch (err) {
      console.error('Error applying standard order:', err);
      notify.admin.error('Gagal menerapkan urutan standar.');
    }
  };

  // Filter Categories
  const filtered = useMemo(() => {
    return categories.filter(c => {
      const matchSearch =
        c.name.toLowerCase().includes(searchTerm.toLowerCase()) ||
        (c.code && c.code.includes(searchTerm)) ||
        (c.description && c.description.toLowerCase().includes(searchTerm.toLowerCase()));

      if (!matchSearch) return false;

      if (selectedGroup === 'all') return true;
      if (selectedGroup === 'active_pos') return c.productCount > 0;
      if (selectedGroup === 'inactive_pos') return c.productCount === 0;
      if (selectedGroup === 'marketplace') return c.isMarketplace;
      if (selectedGroup === 'makanan') return c.group === 'makanan' || c.name.toLowerCase().includes('makan') || c.name.toLowerCase().includes('snack') || c.name.toLowerCase().includes('kue') || c.name.toLowerCase().includes('kopi') || c.name.toLowerCase().includes('teh');
      if (selectedGroup === 'sembako') return c.group === 'sembako' || c.name.toLowerCase().includes('beras') || c.name.toLowerCase().includes('minyak') || c.name.toLowerCase().includes('gula') || c.name.toLowerCase().includes('bumbu');
      if (selectedGroup === 'perawatan') return c.group === 'perawatan' || c.group === 'bayi' || c.name.toLowerCase().includes('sabun') || c.name.toLowerCase().includes('shampo') || c.name.toLowerCase().includes('popok');
      if (selectedGroup === 'kebersihan') return c.group === 'kebersihan' || c.name.toLowerCase().includes('deterjen') || c.name.toLowerCase().includes('bersih');
      return true;
    });
  }, [categories, searchTerm, selectedGroup]);

  // Overall Stats
  const activePosCatsCount = useMemo(() => {
    return categories.filter(c => c.productCount > 0).length;
  }, [categories]);

  const inactivePosCatsCount = useMemo(() => {
    return categories.filter(c => c.productCount === 0).length;
  }, [categories]);

  const totalProductsClassified = useMemo(() => {
    return categories.reduce((acc, c) => acc + c.productCount, 0);
  }, [categories]);

  const marketplaceCatsCount = useMemo(() => {
    return categories.filter(c => c.isMarketplace).length;
  }, [categories]);

  return (
    <div className="max-w-7xl mx-auto p-3 md:p-6 space-y-8">
      <Toaster position="top-right" />

      {/* ── HEADER BANNER ── */}
      <div className="bg-gradient-to-r from-slate-900 via-indigo-950 to-slate-900 text-white rounded-[2.5rem] p-6 md:p-10 shadow-2xl relative overflow-hidden">
        <div className="relative z-10 flex flex-col lg:flex-row justify-between items-start lg:items-center gap-6">
          <div className="space-y-3 max-w-2xl">
            <div className="inline-flex items-center gap-2 px-3.5 py-1.5 rounded-full bg-blue-500/20 border border-blue-400/30 text-blue-300 text-xs font-bold tracking-wider uppercase">
              <Sparkles size={14} className="text-amber-400 animate-pulse" />
              SINKRONISASI RESMI SHOPEE & TIKTOK SHOP 2026
            </div>
            <h1 className="text-3xl md:text-4xl font-black tracking-tight text-white flex items-center gap-3">
              <Layers className="text-blue-400" size={36} /> Category Matrix
            </h1>
            <p className="text-slate-300 text-sm leading-relaxed font-normal">
              Kelola kategori inventaris toko yang diselaraskan dengan skema komisi & potongan resmi marketplace agar penetapan harga dan kalkulator profit tidak boncos.
            </p>
          </div>

          <div className="flex flex-wrap items-center gap-2.5">
            {/* Sync Marketplace Categories */}
            <button
              onClick={handleSyncMarketplace}
              disabled={isSyncing}
              className="px-4 py-3.5 bg-indigo-600/80 hover:bg-indigo-600 border border-indigo-400/40 rounded-2xl text-xs font-black tracking-wider text-white flex items-center gap-2 shadow-lg active:scale-95 transition-all"
              title="Tambahkan semua kategori resmi marketplace yang belum ada di database"
            >
              <RefreshCw size={16} className={isSyncing ? "animate-spin" : ""} />
              {isSyncing ? "MENYINKRONKAN..." : "SYNC MARKETPLACE"}
            </button>

            {/* Auto Classify Products */}
            <button
              onClick={() => {
                setClassifyResult(null);
                setShowAutoModal(true);
              }}
              className="px-5 py-3.5 bg-gradient-to-r from-amber-500 to-orange-500 hover:from-amber-600 hover:to-orange-600 text-slate-950 font-black rounded-2xl text-xs tracking-wider flex items-center gap-2 shadow-xl shadow-amber-500/20 active:scale-95 transition-all"
            >
              <Zap size={16} className="fill-slate-950" />
              OTOMATISASI PENEMPATAN
            </button>

            {/* 1-Click Standard Retail Sorting */}
            <button
              onClick={handleApplyRetailStandardOrder}
              className="px-4 py-3.5 bg-emerald-600/90 hover:bg-emerald-600 border border-emerald-400/40 rounded-2xl text-xs font-black tracking-wider text-white flex items-center gap-2 shadow-lg active:scale-95 transition-all"
              title="Susun urutan kategori otomatis sesuai standar ritel sembako (Sembako terdepan)"
            >
              <Sliders size={16} /> URUTAN STANDAR SEMBAKO
            </button>

            {/* Export Excel */}
            <button
              onClick={handleExport}
              className="p-3.5 bg-white/10 hover:bg-white/20 border border-white/10 rounded-2xl text-slate-200 hover:text-white transition-all shadow-sm"
              title="Unduh data kategori (Excel)"
            >
              <Download size={18} />
            </button>

            {/* New Category */}
            <button
              onClick={() => {
                setEditId(null);
                setFormData({
                  name: '',
                  description: '',
                  code: '',
                  icon: '📦',
                  group: 'makanan',
                  shopeeKat: 'B',
                  shopeeStarAdmin: 9.0,
                  tiktokGroup: '1',
                  tiktokKomisi: 5.25,
                  sort_order: 999,
                  show_on_homepage: true,
                });
                setShowModal(true);
              }}
              className="px-5 py-3.5 bg-white text-slate-900 hover:bg-slate-100 rounded-2xl text-xs font-black tracking-wider flex items-center gap-2 shadow-xl active:scale-95 transition-all"
            >
              <Plus size={16} /> KATEGORI BARU
            </button>
          </div>
        </div>

        {/* Quick Stat Ribbon */}
        <div className="relative z-10 grid grid-cols-2 md:grid-cols-4 gap-4 mt-8 pt-6 border-t border-white/10">
          <div>
            <span className="text-[11px] font-bold text-slate-400 uppercase tracking-widest">Total Kategori</span>
            <p className="text-2xl font-black text-white mt-0.5">{categories.length}</p>
          </div>
          <div>
            <span className="text-[11px] font-bold text-slate-400 uppercase tracking-widest">Aktif di POS & Beranda</span>
            <p className="text-2xl font-black text-emerald-400 mt-0.5">{activePosCatsCount} <span className="text-xs font-semibold text-slate-400">kategori</span></p>
          </div>
          <div>
            <span className="text-[11px] font-bold text-slate-400 uppercase tracking-widest">Belum Aktif (0 Produk)</span>
            <p className="text-2xl font-black text-slate-300 mt-0.5">{inactivePosCatsCount} <span className="text-xs font-semibold text-slate-400">kategori</span></p>
          </div>
          <div>
            <span className="text-[11px] font-bold text-slate-400 uppercase tracking-widest">Total Produk Aktif</span>
            <p className="text-2xl font-black text-amber-400 mt-0.5">{totalProductsClassified.toLocaleString('id-ID')} <span className="text-xs font-semibold text-slate-400">SKU</span></p>
          </div>
        </div>

        {/* Ambient background decoration */}
        <div className="absolute -bottom-16 -right-16 w-80 h-80 bg-blue-500/10 rounded-full blur-3xl pointer-events-none" />
        <div className="absolute -top-16 -left-16 w-80 h-80 bg-amber-500/10 rounded-full blur-3xl pointer-events-none" />
      </div>

      {/* ── FILTER & SEARCH CONTROLS ── */}
      <div className="flex flex-col md:flex-row gap-4 items-stretch md:items-center justify-between">
        {/* Category Tabs */}
        <div className="flex items-center gap-1.5 overflow-x-auto pb-2 md:pb-0 scrollbar-none">
          {[
            { id: 'all', label: 'Semua Kategori', count: categories.length },
            { id: 'active_pos', label: '🟢 Aktif di POS & Beranda', count: activePosCatsCount },
            { id: 'inactive_pos', label: '⚪ Belum Aktif (0 Produk)', count: inactivePosCatsCount },
            { id: 'marketplace', label: 'Official Marketplace', count: marketplaceCatsCount },
            { id: 'makanan', label: '🍪 Snack & Makanan' },
            { id: 'sembako', label: '🛒 Sembako & Dapur' },
            { id: 'perawatan', label: '🧴 Perawatan & Bayi' },
            { id: 'kebersihan', label: '🧼 Kebersihan & Rumah' },
          ].map((tab) => (
            <button
              key={tab.id}
              onClick={() => setSelectedGroup(tab.id)}
              className={`px-4 py-2.5 rounded-2xl text-xs font-black tracking-wider whitespace-nowrap transition-all ${
                selectedGroup === tab.id
                  ? 'bg-slate-900 text-white shadow-md shadow-slate-900/20'
                  : 'bg-white text-slate-600 hover:bg-slate-100 border border-slate-200/60'
              }`}
            >
              {tab.label}
              {tab.count !== undefined && (
                <span className={`ml-2 text-[10px] px-2 py-0.5 rounded-full ${
                  selectedGroup === tab.id ? 'bg-white/20 text-white' : 'bg-slate-100 text-slate-700'
                }`}>
                  {tab.count}
                </span>
              )}
            </button>
          ))}
        </div>

        {/* Search Input */}
        <div className="relative min-w-[280px]">
          <Search className="absolute left-5 top-1/2 -translate-y-1/2 text-slate-400" size={18} />
          <input
            type="text"
            placeholder="Cari kategori, ID (#820368), atau kata kunci..."
            className="w-full pl-13 pr-4 py-3 bg-white border border-slate-200/80 rounded-2xl text-xs font-bold shadow-sm outline-none focus:ring-4 focus:ring-blue-100 focus:border-blue-500 transition-all"
            value={searchTerm}
            onChange={(e) => setSearchTerm(e.target.value)}
          />
        </div>
      </div>

      {/* ── CATEGORY GRID ── */}
      {loading ? (
        <InventorySkeleton />
      ) : filtered.length === 0 ? (
        <div className="bg-white rounded-[2.5rem] p-12 text-center border border-slate-100 shadow-sm">
          <Layers size={48} className="mx-auto text-slate-300 mb-4" />
          <h3 className="text-lg font-bold text-slate-800">Tidak ada kategori ditemukan</h3>
          <p className="text-slate-500 text-xs mt-1">Coba sesuaikan kata kunci pencarian atau klik tombol Sync Marketplace untuk memuat kategori resmi.</p>
          <button
            onClick={handleSyncMarketplace}
            className="mt-6 px-6 py-3 bg-blue-600 text-white rounded-2xl text-xs font-black tracking-wider hover:bg-blue-700 shadow-lg shadow-blue-100 transition-all inline-flex items-center gap-2"
          >
            <RefreshCw size={14} /> SINKRONKAN KATEGORI MARKETPLACE
          </button>
        </div>
      ) : (
        <div className="grid grid-cols-1 md:grid-cols-2 lg:grid-cols-3 gap-6">
          {filtered.map((cat) => (
            <div
              key={cat.id}
              className="bg-white rounded-[2rem] p-7 border border-slate-100 shadow-sm hover:shadow-xl hover:border-blue-100 transition-all group relative overflow-hidden flex flex-col justify-between"
            >
              <div>
                {/* Header Card: Icon + Category Name + Actions */}
                <div className="flex justify-between items-start mb-4">
                  <div className="flex items-center gap-3">
                    <span className="text-3xl p-3 bg-slate-50 border border-slate-100 rounded-2xl group-hover:scale-110 transition-transform">
                      {cat.icon || '📦'}
                    </span>
                    <div>
                      <div className="flex items-center gap-2">
                        <h3 className="text-base font-black text-slate-900 tracking-tight leading-snug">
                          {formatProductName(cat.name)}
                        </h3>
                      </div>
                      {cat.code && (
                        <span className="inline-block text-[10px] font-black text-indigo-600 bg-indigo-50 px-2 py-0.5 rounded-md mt-1 tracking-wider uppercase">
                          ID: #{cat.code}
                        </span>
                      )}
                    </div>
                  </div>

                  <div className="flex items-center gap-1 opacity-70 group-hover:opacity-100 transition-opacity">
                    <button
                      onClick={() => {
                        setDetailCategory(cat);
                        setDetailSearch('');
                      }}
                      className="p-2 text-blue-500 hover:text-blue-700 hover:bg-blue-50 rounded-xl transition-all"
                      title="Lihat Detail & Daftar Produk"
                    >
                      <Eye size={16} />
                    </button>
                    <button
                      onClick={() => {
                        setEditId(cat.id);
                        setFormData({
                          name: cat.name,
                          description: cat.description || '',
                          code: cat.code || '',
                          icon: cat.icon || '📦',
                          group: cat.group || 'makanan',
                          shopeeKat: cat.shopeeKat || 'B',
                          shopeeStarAdmin: cat.shopeeStarAdmin || 9.0,
                          tiktokGroup: cat.tiktokGroup || '1',
                          tiktokKomisi: cat.tiktokKomisi || 5.25,
                          sort_order: cat.sort_order ?? 999,
                          show_on_homepage: cat.show_on_homepage !== false,
                        });
                        setShowModal(true);
                      }}
                      className="p-2 text-slate-400 hover:text-slate-900 hover:bg-slate-50 rounded-xl transition-all"
                      title="Edit Kategori"
                    >
                      <Edit size={16} />
                    </button>
                    <button
                      onClick={() => handleDelete(cat.id, cat.name, cat.productCount)}
                      className="p-2 text-slate-400 hover:text-rose-600 hover:bg-rose-50 rounded-xl transition-all"
                      title="Hapus Kategori"
                    >
                      <Trash2 size={16} />
                    </button>
                  </div>
                </div>

                {/* Status Tampil POS & Beranda */}
                <div className="mb-3">
                  {cat.productCount > 0 ? (
                    <span className="inline-flex items-center gap-1.5 px-3 py-1 rounded-full text-[10px] font-black bg-emerald-50 text-emerald-700 border border-emerald-200">
                      <span className="w-2 h-2 rounded-full bg-emerald-500 animate-pulse shrink-0" />
                      AKTIF DI POS & BERANDA ({cat.productCount} Produk)
                    </span>
                  ) : (
                    <span className="inline-flex items-center gap-1.5 px-3 py-1 rounded-full text-[10px] font-bold bg-slate-100 text-slate-500 border border-slate-200">
                      <span className="w-2 h-2 rounded-full bg-slate-400 shrink-0" />
                      BELUM AKTIF (0 Produk)
                    </span>
                  )}
                </div>

                {/* Description */}
                <p className="text-xs text-slate-500 font-medium line-clamp-2 mb-5 h-8 leading-relaxed">
                  {cat.description || 'Kategori produk terdaftar dalam katalog inventaris Ataya Toko.'}
                </p>

                {/* Marketplace Commission Rates Badges */}
                <div className="grid grid-cols-2 gap-2 mb-6">
                  {/* Shopee Badge */}
                  <div className="bg-orange-50 border border-orange-200/70 p-2.5 rounded-xl flex flex-col gap-0.5">
                    <div className="flex items-center justify-between">
                      <span className="text-[10px] font-black text-orange-800 tracking-wider uppercase">Shopee</span>
                      <span className="text-[9px] font-bold px-1.5 py-0.2 rounded bg-orange-200 text-orange-900">
                        Kat {cat.shopeeKat || 'A'}
                      </span>
                    </div>
                    <span className="text-xs font-black text-orange-950 mt-0.5">
                      {cat.shopeeStarAdmin ? `${cat.shopeeStarAdmin}%` : '10.0%'}
                      <span className="text-[10px] font-normal text-orange-700 ml-1">Star</span>
                    </span>
                  </div>

                  {/* TikTok Badge */}
                  <div className="bg-pink-50 border border-pink-200/70 p-2.5 rounded-xl flex flex-col gap-0.5">
                    <div className="flex items-center justify-between">
                      <span className="text-[10px] font-black text-pink-800 tracking-wider uppercase">TikTok</span>
                      <span className="text-[9px] font-bold px-1.5 py-0.2 rounded bg-pink-200 text-pink-900">
                        Grup {cat.tiktokGroup || '1'}
                      </span>
                    </div>
                    <span className="text-xs font-black text-pink-950 mt-0.5">
                      {cat.tiktokKomisi ? `${cat.tiktokKomisi}%` : '5.25%'}
                      <span className="text-[10px] font-normal text-pink-700 ml-1">Komisi</span>
                    </span>
                  </div>
                </div>
              </div>

              {/* Footer: SKU Count + Link */}
              <div className="flex items-center justify-between pt-4 border-t border-slate-100">
                <div className="flex items-center gap-2">
                  <div className="p-1.5 bg-slate-100 rounded-lg text-slate-500">
                    <Package size={14} />
                  </div>
                  <span className="text-xs font-black text-slate-900">
                    {cat.productCount.toLocaleString('id-ID')}
                    <span className="text-slate-400 font-bold text-[10px] uppercase ml-1">Produk</span>
                  </span>
                </div>

                <Link
                  href={`/admin/products?category=${encodeURIComponent(cat.name)}`}
                  className="text-[11px] font-black text-blue-600 hover:text-blue-700 tracking-wider uppercase flex items-center gap-1 hover:gap-2 transition-all"
                >
                  LIHAT SKU <ChevronRight size={14} />
                </Link>
              </div>

              {/* Homepage Controls */}
              <div className="flex items-center justify-between pt-3 mt-2 border-t border-slate-50 gap-2">
                <div className="flex items-center gap-2">
                  <button
                    type="button"
                    title={cat.show_on_homepage ? 'Tampil di beranda (klik untuk sembunyikan)' : 'Tersembunyi dari beranda (klik untuk tampilkan)'}
                    onClick={async () => {
                      const newVal = !cat.show_on_homepage;
                      const { data: existing } = await (await import('@/lib/supabase')).supabase.from('categories').select('raw_data').eq('id', cat.id).single();
                      const raw = existing?.raw_data || {};
                      await (await import('@/lib/supabase')).supabase.from('categories').update({ raw_data: { ...raw, show_on_homepage: newVal } }).eq('id', cat.id);
                      setCategories(prev => prev.map(c => c.id === cat.id ? { ...c, show_on_homepage: newVal } : c));
                    }}
                    className={`flex items-center gap-1 text-[10px] font-black px-2 py-1 rounded-lg transition-all ${cat.show_on_homepage ? 'bg-emerald-50 text-emerald-700 border border-emerald-200' : 'bg-slate-100 text-slate-500 border border-slate-200'}`}
                  >
                    <span>{cat.show_on_homepage ? '🏠 Beranda' : '🔒 Tersembunyi'}</span>
                  </button>
                </div>
                <div className="flex items-center gap-1.5">
                  <span className="text-[10px] text-slate-400 font-bold">Urutan:</span>
                  <div className="flex items-center border border-slate-200 rounded-lg overflow-hidden bg-white">
                    <button
                      type="button"
                      onClick={() => handleShiftOrder(cat.id, -1)}
                      className="p-1 hover:bg-slate-100 text-slate-600 transition-colors"
                      title="Geser Tampil Lebih Depan (Urutan -1)"
                    >
                      <ArrowUp size={12} />
                    </button>
                    <input
                      type="number"
                      min={1}
                      value={cat.sort_order ?? 999}
                      onChange={(e) => handleUpdateOrder(cat.id, Number(e.target.value))}
                      className="w-12 text-center text-xs font-black px-1 py-0.5 bg-transparent focus:outline-none"
                      title="Ketik angka urutan langsung"
                    />
                    <button
                      type="button"
                      onClick={() => handleShiftOrder(cat.id, 1)}
                      className="p-1 hover:bg-slate-100 text-slate-600 transition-colors"
                      title="Geser Tampil Lebih Belakang (Urutan +1)"
                    >
                      <ArrowDown size={12} />
                    </button>
                  </div>
                </div>
              </div>
            </div>
          ))}
        </div>
      )}

      {/* ── MODAL: OTOMATISASI PENEMPATAN KATEGORI ── */}
      {showAutoModal && (
        <div className="fixed inset-0 z-[100] flex items-center justify-center p-4">
          <div className="absolute inset-0 bg-slate-950/60 backdrop-blur-md" onClick={() => !isClassifying && setShowAutoModal(false)} />
          <div className="bg-white w-full max-w-xl rounded-[2.5rem] p-6 md:p-9 relative z-10 shadow-2xl animate-in zoom-in-95 duration-200 max-h-[90vh] overflow-y-auto">
            {/* Modal Header */}
            <div className="flex justify-between items-start mb-6">
              <div className="flex items-center gap-3">
                <div className="p-3 bg-amber-100 text-amber-700 rounded-2xl">
                  <Zap size={24} className="fill-amber-500" />
                </div>
                <div>
                  <h2 className="text-xl font-black text-slate-900 tracking-tight">Otomatisasi Penempatan Kategori</h2>
                  <p className="text-xs font-bold text-slate-400 uppercase tracking-wider mt-0.5">Klasifikasi Cerdas Marketplace</p>
                </div>
              </div>
              <button
                disabled={isClassifying}
                onClick={() => setShowAutoModal(false)}
                className="p-2 text-slate-400 hover:text-slate-700 rounded-full hover:bg-slate-100 transition-all"
              >
                <X size={20} />
              </button>
            </div>

            {/* Explanation */}
            <div className="bg-slate-50 border border-slate-200/80 rounded-2xl p-4.5 mb-6 text-xs text-slate-600 space-y-2">
              <p className="font-bold text-slate-800 flex items-center gap-1.5">
                <HelpCircle size={14} className="text-blue-600" /> Bagaimana cara kerja penempatan otomatis?
              </p>
              <p className="leading-relaxed">
                Algoritma akan memindai nama setiap produk dan mencocokkannya ke kategori marketplace yang paling tepat berdasarkan kata kunci:
              </p>
              <ul className="grid grid-cols-1 sm:grid-cols-2 gap-1.5 pt-1 text-[11px] font-semibold text-slate-700">
                <li className="flex items-center gap-1.5">🍪 Bakpia, Abon, Roti → Kue & Pastri</li>
                <li className="flex items-center gap-1.5">🍜 Indomie, Mie, Bihun → Mie Instan</li>
                <li className="flex items-center gap-1.5">☕ Kopi, Kapal Api → Kopi</li>
                <li className="flex items-center gap-1.5">🍳 Minyak, Bimoli → Minyak Goreng</li>
                <li className="flex items-center gap-1.5">🧼 Rinso, SoKlin, Downy → Deterjen</li>
                <li className="flex items-center gap-1.5">🧴 Lifebuoy, Biore → Sabun Mandi</li>
              </ul>
            </div>

            {/* Scope Selection */}
            <div className="space-y-3 mb-6">
              <label className="text-xs font-black text-slate-700 uppercase tracking-wider">Pilih Lingkup Produk:</label>
              
              <div
                onClick={() => !isClassifying && setAutoScope('generic')}
                className={`p-4 rounded-2xl border-2 cursor-pointer transition-all flex items-start gap-3 ${
                  autoScope === 'generic' ? 'border-amber-500 bg-amber-50/50' : 'border-slate-100 hover:border-slate-200 bg-white'
                }`}
              >
                <input
                  type="radio"
                  name="scope"
                  checked={autoScope === 'generic'}
                  onChange={() => setAutoScope('generic')}
                  disabled={isClassifying}
                  className="mt-0.5 text-amber-600 focus:ring-amber-500"
                />
                <div>
                  <div className="flex items-center gap-2">
                    <span className="text-xs font-black text-slate-900">Hanya Produk Tanpa Kategori / Kategori Umum</span>
                    <span className="text-[10px] bg-amber-200 text-amber-900 px-2 py-0.2 font-black rounded-full">REKOMENDASI</span>
                  </div>
                  <p className="text-[11px] text-slate-500 mt-0.5">
                    Memperbaiki produk yang berlabel generic seperti &quot;Semua&quot;, &quot;Lain-lain&quot;, &quot;Pokok&quot;, atau kosong (~2.000+ produk) tanpa mengubah kategori produk yang sudah rapi.
                  </p>
                </div>
              </div>

              <div
                onClick={() => !isClassifying && setAutoScope('all')}
                className={`p-4 rounded-2xl border-2 cursor-pointer transition-all flex items-start gap-3 ${
                  autoScope === 'all' ? 'border-amber-500 bg-amber-50/50' : 'border-slate-100 hover:border-slate-200 bg-white'
                }`}
              >
                <input
                  type="radio"
                  name="scope"
                  checked={autoScope === 'all'}
                  onChange={() => setAutoScope('all')}
                  disabled={isClassifying}
                  className="mt-0.5 text-amber-600 focus:ring-amber-500"
                />
                <div>
                  <span className="text-xs font-black text-slate-900">Seluruh Katalog Produk (Penuh)</span>
                  <p className="text-[11px] text-slate-500 mt-0.5">
                    Memindai dan mengkalibrasi ulang seluruh produk (5.600+ SKU) ke kategori marketplace paling akurat.
                  </p>
                </div>
              </div>
            </div>

            {/* Results Display */}
            {classifyResult && (
              <div className="bg-emerald-50 border border-emerald-200 rounded-2xl p-5 mb-6 animate-in fade-in duration-300">
                <div className="flex items-center gap-2 text-emerald-800 font-black text-sm mb-3">
                  <CheckCircle2 size={18} className="text-emerald-600" />
                  Penempatan Kategori Selesai!
                </div>
                <div className="grid grid-cols-3 gap-2 text-center mb-4">
                  <div className="bg-white p-2.5 rounded-xl border border-emerald-100">
                    <span className="text-[10px] font-bold text-slate-400 uppercase">Dipindai</span>
                    <p className="text-base font-black text-slate-900">{classifyResult.scanned}</p>
                  </div>
                  <div className="bg-white p-2.5 rounded-xl border border-emerald-100">
                    <span className="text-[10px] font-bold text-emerald-600 uppercase">Berhasil Dialihkan</span>
                    <p className="text-base font-black text-emerald-600">+{classifyResult.updated}</p>
                  </div>
                  <div className="bg-white p-2.5 rounded-xl border border-emerald-100">
                    <span className="text-[10px] font-bold text-slate-400 uppercase">Tetap / Lewati</span>
                    <p className="text-base font-black text-slate-600">{classifyResult.skipped}</p>
                  </div>
                </div>

                {Object.keys(classifyResult.categoryStats).length > 0 && (
                  <div className="space-y-1.5 pt-2 border-t border-emerald-200/60">
                    <span className="text-[10px] font-bold text-emerald-800 uppercase tracking-wider">Top Kategori Baru Ditempatkan:</span>
                    <div className="flex flex-wrap gap-1.5 max-h-32 overflow-y-auto pt-1">
                      {Object.entries(classifyResult.categoryStats)
                        .sort((a, b) => b[1] - a[1])
                        .slice(0, 8)
                        .map(([catName, count]) => (
                          <span key={catName} className="text-[10px] bg-white border border-emerald-200 px-2 py-0.5 rounded-md font-bold text-slate-700">
                            {catName}: <strong className="text-emerald-700 font-black">{count}</strong>
                          </span>
                        ))}
                    </div>
                  </div>
                )}
              </div>
            )}

            {/* Actions */}
            <div className="flex gap-3 pt-2">
              <button
                type="button"
                disabled={isClassifying}
                onClick={() => setShowAutoModal(false)}
                className="flex-1 py-4 text-xs font-black tracking-wider text-slate-500 bg-slate-100 hover:bg-slate-200 rounded-2xl transition-all"
              >
                {classifyResult ? "TUTUP" : "BATAL"}
              </button>

              <button
                type="button"
                disabled={isClassifying}
                onClick={handleRunAutoClassify}
                className="flex-[2] py-4 bg-gradient-to-r from-amber-500 to-orange-500 hover:from-amber-600 hover:to-orange-600 text-slate-950 font-black rounded-2xl text-xs tracking-wider shadow-xl shadow-amber-500/20 active:scale-95 transition-all flex items-center justify-center gap-2"
              >
                {isClassifying ? (
                  <>
                    <Activity className="animate-spin" size={16} />
                    MEMPROSES PENEMPATAN OTOMATIS...
                  </>
                ) : (
                  <>
                    <Zap size={16} className="fill-slate-950" />
                    MULAI PENEMPATAN OTOMATIS
                  </>
                )}
              </button>
            </div>
          </div>
        </div>
      )}

      {/* ── MODAL: CREATE / EDIT CATEGORY ── */}
      {showModal && (
        <div className="fixed inset-0 z-[100] flex items-center justify-center p-4">
          <div className="absolute inset-0 bg-slate-950/50 backdrop-blur-sm" onClick={() => !isSaving && setShowModal(false)} />
          <div className="bg-white w-full max-w-lg rounded-[2.5rem] p-6 md:p-8 relative z-10 shadow-2xl animate-in zoom-in-95 duration-200 max-h-[90vh] overflow-y-auto">
            <div className="flex justify-between items-center mb-6">
              <div>
                <h2 className="text-2xl font-black text-slate-900 tracking-tight">{editId ? 'Edit Kategori' : 'Kategori Baru'}</h2>
                <p className="text-xs font-bold text-slate-400 uppercase tracking-wider mt-0.5">Pengaturan Klasifikasi & Tarif Marketplace</p>
              </div>
              <button onClick={() => setShowModal(false)} className="p-2 text-slate-400 hover:text-slate-700 rounded-full hover:bg-slate-100 transition-all">
                <X size={20} />
              </button>
            </div>

            <form onSubmit={handleSubmit} className="space-y-5">
              {/* Name & Icon */}
              <div className="grid grid-cols-4 gap-3">
                <div className="col-span-1 space-y-1.5">
                  <label className="text-[11px] font-black text-slate-400 uppercase tracking-wider">Emoji</label>
                  <input
                    type="text"
                    value={formData.icon}
                    onChange={(e) => setFormData({ ...formData, icon: e.target.value })}
                    className="w-full bg-slate-50 border border-slate-200 rounded-2xl px-3 py-3.5 text-center text-xl outline-none focus:ring-4 focus:ring-blue-100 transition-all"
                  />
                </div>
                <div className="col-span-3 space-y-1.5">
                  <label className="text-[11px] font-black text-slate-400 uppercase tracking-wider">Nama Kategori</label>
                  <input
                    required
                    placeholder="e.g. Kue Camilan & Roti Pastri (820368)"
                    className="w-full bg-slate-50 border border-slate-200 rounded-2xl px-4 py-3.5 text-xs font-bold outline-none focus:ring-4 focus:ring-blue-100 transition-all"
                    value={formData.name}
                    onChange={(e) => setFormData({ ...formData, name: e.target.value })}
                  />
                </div>
              </div>

              {/* Code ID & Group */}
              <div className="grid grid-cols-2 gap-3">
                <div className="space-y-1.5">
                  <label className="text-[11px] font-black text-slate-400 uppercase tracking-wider">Kode ID Marketplace</label>
                  <input
                    placeholder="e.g. 820368"
                    className="w-full bg-slate-50 border border-slate-200 rounded-2xl px-4 py-3.5 text-xs font-bold outline-none focus:ring-4 focus:ring-blue-100 transition-all"
                    value={formData.code}
                    onChange={(e) => setFormData({ ...formData, code: e.target.value })}
                  />
                </div>
                <div className="space-y-1.5">
                  <label className="text-[11px] font-black text-slate-400 uppercase tracking-wider">Grup Sektor</label>
                  <select
                    className="w-full bg-slate-50 border border-slate-200 rounded-2xl px-3 py-3.5 text-xs font-bold outline-none focus:ring-4 focus:ring-blue-100 transition-all"
                    value={formData.group}
                    onChange={(e) => setFormData({ ...formData, group: e.target.value })}
                  >
                    <option value="makanan">🍪 Makanan & Snack</option>
                    <option value="sembako">🛒 Sembako & Dapur</option>
                    <option value="perawatan">🧴 Perawatan & Kecantikan</option>
                    <option value="bayi">🍼 Bayi & Anak</option>
                    <option value="kebersihan">🧼 Kebersihan & Rumah</option>
                    <option value="lainnya">📦 Lainnya</option>
                  </select>
                </div>
              </div>

              {/* Marketplace Rates Mapping */}
              <div className="bg-slate-50 p-4 rounded-2xl border border-slate-200 space-y-3">
                <span className="text-[11px] font-black text-slate-700 uppercase tracking-wider flex items-center gap-1.5">
                  <Layers size={14} className="text-blue-600" /> Tarif Komisi Marketplace (Verified 2026)
                </span>

                <div className="grid grid-cols-2 gap-3">
                  <div>
                    <label className="text-[10px] font-bold text-orange-800 uppercase">Shopee Kategori</label>
                    <select
                      className="w-full bg-white border border-orange-200 rounded-xl px-3 py-2 text-xs font-bold mt-1"
                      value={formData.shopeeKat}
                      onChange={(e) => {
                        const kat = e.target.value as any;
                        const rates: Record<string, number> = { A: 10.0, B: 9.0, C: 6.75, D: 5.25, E: 4.25, X: 2.5 };
                        setFormData({ ...formData, shopeeKat: kat, shopeeStarAdmin: rates[kat] || 9.0 });
                      }}
                    >
                      <option value="B">Kat B · Snack/Bakpia/Kosmetik (9.0%)</option>
                      <option value="A">Kat A · Makanan Umum/Sembako (10.0%)</option>
                      <option value="C">Kat C · Susu/Vitamin (6.75%)</option>
                      <option value="D">Kat D · Elektronik (5.25%)</option>
                      <option value="E">Kat E · Logam Mulia (4.25%)</option>
                    </select>
                  </div>

                  <div>
                    <label className="text-[10px] font-bold text-pink-800 uppercase">TikTok Shop Komisi</label>
                    <select
                      className="w-full bg-white border border-pink-200 rounded-xl px-3 py-2 text-xs font-bold mt-1"
                      value={formData.tiktokGroup}
                      onChange={(e) => {
                        const grp = e.target.value;
                        const rates: Record<string, number> = { B: 9.5, '1': 5.25, '2': 6.30, '3': 3.15, D: 6.97 };
                        setFormData({ ...formData, tiktokGroup: grp, tiktokKomisi: rates[grp] || 5.25 });
                      }}
                    >
                      <option value="B">Grup B · Bakpia/Snack/Roti (9.5%)</option>
                      <option value="1">Grup 1 · Makanan & Sembako Umum (5.25%)</option>
                      <option value="2">Grup 2 · Kesehatan & Elektronik (6.30%)</option>
                      <option value="3">Grup 3 · Gadget & Komputer (3.15%)</option>
                    </select>
                  </div>
                </div>
              </div>

              {/* Description */}
              <div className="space-y-1.5">
                <label className="text-[11px] font-black text-slate-400 uppercase tracking-wider">Deskripsi</label>
                <textarea
                  rows={2}
                  placeholder="Detail singkat tentang kategori ini..."
                  className="w-full bg-slate-50 border border-slate-200 rounded-2xl px-4 py-3 text-xs font-bold outline-none focus:ring-4 focus:ring-blue-100 transition-all resize-none"
                  value={formData.description}
                  onChange={(e) => setFormData({ ...formData, description: e.target.value })}
                />
              </div>

              {/* Homepage Display Settings */}
              <div className="bg-emerald-50 border border-emerald-200 rounded-2xl p-4 space-y-3">
                <span className="text-[11px] font-black text-emerald-800 uppercase tracking-wider flex items-center gap-1.5">
                  🏠 Tampilan Beranda Web
                </span>
                <div className="grid grid-cols-2 gap-3">
                  <div className="space-y-1.5">
                    <label className="text-[10px] font-bold text-slate-500 uppercase">Urutan Tampil</label>
                    <input
                      type="number"
                      min={1}
                      placeholder="999"
                      className="w-full bg-white border border-slate-200 rounded-xl px-3 py-2 text-xs font-bold outline-none focus:ring-2 focus:ring-emerald-300"
                      value={formData.sort_order ?? 999}
                      onChange={(e) => setFormData({ ...formData, sort_order: Number(e.target.value) })}
                    />
                    <p className="text-[9px] text-slate-400 font-medium">Angka kecil = tampil lebih awal</p>
                  </div>
                  <div className="space-y-1.5 flex flex-col justify-center">
                    <label className="flex items-center gap-2.5 cursor-pointer p-3 bg-white border border-emerald-200 rounded-xl hover:bg-emerald-50 transition-colors">
                      <input
                        type="checkbox"
                        className="w-4 h-4 rounded accent-emerald-600"
                        checked={formData.show_on_homepage !== false}
                        onChange={(e) => setFormData({ ...formData, show_on_homepage: e.target.checked })}
                      />
                      <div>
                        <p className="text-xs font-black text-slate-800">Tampil di Beranda</p>
                        <p className="text-[9px] text-slate-400 font-medium">Aktifkan agar muncul di halaman utama pembeli</p>
                      </div>
                    </label>
                  </div>
                </div>
              </div>

              {/* Form Buttons */}
              <div className="pt-2 flex gap-3">
                <button
                  type="button"
                  onClick={() => setShowModal(false)}
                  className="flex-1 py-4 text-xs font-black tracking-wider text-slate-500 bg-slate-100 hover:bg-slate-200 rounded-2xl transition-all"
                >
                  BATAL
                </button>
                <button
                  type="submit"
                  disabled={isSaving}
                  className="flex-1 py-4 bg-blue-600 text-white rounded-2xl text-xs font-black tracking-wider shadow-xl shadow-blue-100 hover:bg-blue-700 active:scale-95 transition-all flex items-center justify-center gap-2"
                >
                  {isSaving ? <Activity className="animate-spin" size={16} /> : <><Save size={16} /> SIMPAN</>}
                </button>
              </div>
            </form>
          </div>
        </div>
      )}

      {/* DETAIL KATEGORI MODAL */}
      {detailCategory && (() => {
        const keyExact = detailCategory.name.toLowerCase();
        const keyClean = cleanCategoryName(detailCategory.name).toLowerCase();
        const rawList = productsByCategory[keyExact] || productsByCategory[keyClean] || [];
        const q = detailSearch.trim().toLowerCase();
        const filteredItems = q
          ? rawList.filter(
              (item) =>
                item.name.toLowerCase().includes(q) ||
                item.sku.toLowerCase().includes(q)
            )
          : rawList;
        const totalStock = rawList.reduce((sum, item) => sum + item.stock, 0);
        const totalAssetModal = rawList.reduce(
          (sum, item) => sum + Math.max(0, item.stock) * Math.max(0, item.costPrice),
          0
        );

        return (
          <div className="fixed inset-0 z-[110] flex items-center justify-center p-3 sm:p-4 bg-slate-950/50 backdrop-blur-sm">
            <div className="bg-white rounded-3xl w-full max-w-3xl max-h-[90dvh] flex flex-col overflow-hidden shadow-2xl border border-slate-100">
              {/* Header */}
              <div className="p-5 sm:p-6 border-b border-slate-100 flex items-start justify-between gap-4 bg-slate-50/70">
                <div className="flex items-start gap-3.5 min-w-0">
                  <div className="w-12 h-12 rounded-2xl bg-white border border-slate-200 flex items-center justify-center text-2xl shadow-2xs shrink-0">
                    {detailCategory.icon || '📦'}
                  </div>
                  <div className="min-w-0">
                    <div className="flex items-center gap-2 flex-wrap">
                      <h2 className="text-lg sm:text-xl font-extrabold text-slate-900 truncate">
                        {detailCategory.name}
                      </h2>
                      {detailCategory.productCount > 0 ? (
                        <span className="px-2.5 py-0.5 rounded-full text-[10px] font-bold bg-emerald-50 text-emerald-700 border border-emerald-200">
                          Aktif di POS &amp; Web
                        </span>
                      ) : (
                        <span className="px-2.5 py-0.5 rounded-full text-[10px] font-bold bg-slate-100 text-slate-500 border border-slate-200">
                          Belum Ada Produk Aktif
                        </span>
                      )}
                    </div>
                    <p className="text-xs text-slate-500 mt-1">
                      Slug: <span className="font-mono text-slate-700">/{detailCategory.slug}</span>
                      {detailCategory.code ? ` · Kode: ${detailCategory.code}` : ''}
                      {` · Urutan Beranda: #${detailCategory.sort_order ?? 999}`}
                    </p>
                  </div>
                </div>
                <button
                  type="button"
                  onClick={() => setDetailCategory(null)}
                  className="p-2 rounded-xl text-slate-400 hover:text-slate-700 hover:bg-slate-200/60 transition-colors"
                >
                  <X size={18} />
                </button>
              </div>

              {/* Body */}
              <div className="p-5 sm:p-6 overflow-y-auto flex-1 space-y-5">
                {/* Ringkasan Metrik */}
                <div className="grid grid-cols-2 sm:grid-cols-4 gap-3">
                  <div className="bg-slate-50 border border-slate-200/80 rounded-2xl p-3.5">
                    <p className="text-[11px] font-semibold text-slate-500">Produk Aktif</p>
                    <p className="text-lg font-extrabold text-slate-900 tabular-nums mt-0.5">
                      {rawList.length}
                    </p>
                  </div>
                  <div className="bg-slate-50 border border-slate-200/80 rounded-2xl p-3.5">
                    <p className="text-[11px] font-semibold text-slate-500">Total Stok Unit</p>
                    <p className="text-lg font-extrabold text-blue-700 tabular-nums mt-0.5">
                      {totalStock.toLocaleString('id-ID')}
                    </p>
                  </div>
                  <div className="bg-slate-50 border border-slate-200/80 rounded-2xl p-3.5">
                    <p className="text-[11px] font-semibold text-slate-500">Nilai Aset Modal</p>
                    <p className="text-sm sm:text-base font-extrabold text-emerald-700 tabular-nums mt-1">
                      Rp{totalAssetModal.toLocaleString('id-ID')}
                    </p>
                  </div>
                  <div className="bg-slate-50 border border-slate-200/80 rounded-2xl p-3.5">
                    <p className="text-[11px] font-semibold text-slate-500">Fee Shopee / TikTok</p>
                    <p className="text-sm font-extrabold text-slate-800 tabular-nums mt-1">
                      {detailCategory.shopeeStarAdmin ?? 9}% / {detailCategory.tiktokKomisi ?? 5.25}%
                    </p>
                  </div>
                </div>

                {detailCategory.description && (
                  <p className="text-xs text-slate-600 bg-slate-50 border border-slate-100 rounded-2xl p-3.5 leading-relaxed">
                    {detailCategory.description}
                  </p>
                )}

                {/* Search & Daftar Produk */}
                <div className="space-y-3">
                  <div className="flex flex-col sm:flex-row sm:items-center justify-between gap-2">
                    <div className="flex items-center gap-2.5">
                      <h3 className="text-xs font-bold uppercase tracking-wider text-slate-600">
                        Daftar Produk dalam Kategori ({filteredItems.length})
                      </h3>
                      {filteredItems.length > 0 && (
                        <button
                          type="button"
                          onClick={() => {
                            const visibleIds = filteredItems.map((i) => i.id);
                            const allSelected = visibleIds.every((id) => selectedDetailIds.includes(id));
                            if (allSelected) {
                              setSelectedDetailIds((prev) => prev.filter((id) => !visibleIds.includes(id)));
                            } else {
                              setSelectedDetailIds((prev) => Array.from(new Set([...prev, ...visibleIds])));
                            }
                          }}
                          className="text-[11px] font-bold text-blue-600 hover:text-blue-700 bg-blue-50 hover:bg-blue-100 px-2.5 py-1 rounded-lg transition-colors"
                        >
                          {filteredItems.every((i) => selectedDetailIds.includes(i.id))
                            ? 'Batal Pilih'
                            : 'Pilih Semua'}
                        </button>
                      )}
                    </div>
                    <div className="relative w-full sm:w-64">
                      <Search size={14} className="absolute left-3 top-1/2 -translate-y-1/2 text-slate-400" />
                      <input
                        type="text"
                        placeholder="Cari nama atau SKU..."
                        value={detailSearch}
                        onChange={(e) => setDetailSearch(e.target.value)}
                        className="w-full pl-9 pr-3 py-2 bg-slate-50 border border-slate-200 rounded-xl text-xs font-medium outline-none focus:bg-white focus:border-blue-400"
                      />
                    </div>
                  </div>

                  {selectedDetailIds.length > 0 && (
                    <div className="p-3 bg-teal-50/80 border border-teal-200 rounded-2xl flex flex-col sm:flex-row sm:items-center justify-between gap-2.5">
                      <span className="text-xs font-bold text-teal-900">
                        {selectedDetailIds.length} produk dipilih untuk dipindah:
                      </span>
                      <div className="flex flex-wrap items-center gap-2">
                        <select
                          value={moveTargetCategory}
                          onChange={(e) => setMoveTargetCategory(e.target.value)}
                          className="px-3 py-1.5 bg-white border border-teal-200 rounded-xl text-xs font-semibold text-slate-800 outline-none focus:border-teal-500 min-w-[180px]"
                        >
                          <option value="">-- Pilih Kategori Tujuan --</option>
                          {categories
                            .filter((c) => c.name.toLowerCase() !== detailCategory.name.toLowerCase())
                            .map((c) => (
                              <option key={c.id} value={c.name}>
                                {c.icon || '📦'} {c.name} ({c.productCount})
                              </option>
                            ))}
                        </select>
                        <button
                          type="button"
                          disabled={isMovingProducts || !moveTargetCategory.trim()}
                          onClick={async () => {
                            if (!moveTargetCategory.trim() || selectedDetailIds.length === 0) return;
                            setIsMovingProducts(true);
                            try {
                              const res = await bulkMoveCategoryAction(selectedDetailIds, moveTargetCategory.trim());
                              if (!res.success) {
                                throw new Error(res.error || 'Gagal memindahkan produk');
                              }
                              notify.admin.success(
                                `${res.updated} produk dipindahkan ke "${moveTargetCategory.trim()}"`
                              );
                              setSelectedDetailIds([]);
                              setMoveTargetCategory('');
                              await fetchData();
                            } catch (err: any) {
                              notify.admin.error(err?.message || 'Gagal memindahkan produk');
                            } finally {
                              setIsMovingProducts(false);
                            }
                          }}
                          className="px-3.5 py-1.5 bg-teal-600 hover:bg-teal-700 disabled:opacity-50 text-white rounded-xl text-xs font-bold inline-flex items-center gap-1.5 transition-colors"
                        >
                          <FolderInput size={13} />
                          {isMovingProducts ? 'Memindahkan...' : `Pindahkan (${selectedDetailIds.length})`}
                        </button>
                      </div>
                    </div>
                  )}

                  {filteredItems.length === 0 ? (
                    <div className="p-8 text-center bg-slate-50 rounded-2xl border border-slate-100">
                      <Package size={24} className="mx-auto text-slate-300 mb-2" />
                      <p className="text-xs font-bold text-slate-500">
                        {rawList.length === 0
                          ? 'Belum ada produk aktif di kategori ini.'
                          : 'Tidak ada produk yang cocok dengan pencarian.'}
                      </p>
                    </div>
                  ) : (
                    <div className="border border-slate-200/80 rounded-2xl overflow-hidden">
                      <div className="max-h-72 overflow-y-auto divide-y divide-slate-100">
                        {filteredItems.map((item) => {
                          const isChecked = selectedDetailIds.includes(item.id);
                          return (
                            <div
                              key={item.id}
                              onClick={() =>
                                setSelectedDetailIds((prev) =>
                                  prev.includes(item.id)
                                    ? prev.filter((id) => id !== item.id)
                                    : [...prev, item.id]
                                )
                              }
                              className={`px-4 py-3 flex items-center justify-between gap-3 cursor-pointer transition-colors ${
                                isChecked ? 'bg-teal-50/60' : 'hover:bg-slate-50/70'
                              }`}
                            >
                              <div className="flex items-center gap-3 min-w-0">
                                <input
                                  type="checkbox"
                                  checked={isChecked}
                                  onChange={() =>
                                    setSelectedDetailIds((prev) =>
                                      prev.includes(item.id)
                                        ? prev.filter((id) => id !== item.id)
                                        : [...prev, item.id]
                                    )
                                  }
                                  onClick={(e) => e.stopPropagation()}
                                  aria-label={`Pilih ${item.name}`}
                                  className="w-4 h-4 rounded border-slate-300 text-teal-600 focus:ring-teal-500 shrink-0 cursor-pointer"
                                />
                                <div className="min-w-0">
                                  <p className="text-xs font-bold text-slate-800 truncate">{item.name}</p>
                                  <p className="text-[11px] text-slate-400 font-medium mt-0.5 tabular-nums">
                                    SKU: {item.sku} · Stok: <span className={item.stock <= 0 ? 'text-rose-600 font-bold' : 'text-slate-600 font-semibold'}>{item.stock} {item.unit}</span>
                                  </p>
                                </div>
                              </div>
                              <div className="flex items-center gap-3 shrink-0" onClick={(e) => e.stopPropagation()}>
                                <div className="text-right tabular-nums">
                                  <p className="text-xs font-extrabold text-emerald-700">
                                    Rp{item.price.toLocaleString('id-ID')}
                                  </p>
                                  <p className="text-[10px] text-slate-400">
                                    HPP Rp{item.costPrice.toLocaleString('id-ID')}
                                  </p>
                                </div>
                                <Link
                                  href={`/admin/products/edit/${item.id}`}
                                  className="px-2.5 py-1.5 bg-blue-50 hover:bg-blue-100 text-blue-700 rounded-lg text-[11px] font-bold transition-colors"
                                >
                                  Edit
                                </Link>
                              </div>
                            </div>
                          );
                        })}
                      </div>
                    </div>
                  )}
                </div>
              </div>

              {/* Footer */}
              <div className="p-4 sm:p-5 border-t border-slate-100 bg-slate-50/60 flex flex-wrap items-center justify-between gap-2">
                <Link
                  href={`/kategori/${encodeURIComponent(detailCategory.slug)}`}
                  target="_blank"
                  className="px-3.5 py-2 bg-white border border-slate-200 hover:bg-slate-100 text-slate-700 rounded-xl text-xs font-bold inline-flex items-center gap-1.5 transition-colors"
                >
                  <ExternalLink size={14} /> Lihat di Website
                </Link>
                <div className="flex items-center gap-2">
                  <button
                    type="button"
                    onClick={() => {
                      const cat = detailCategory;
                      setDetailCategory(null);
                      setEditId(cat.id);
                      setFormData({
                        name: cat.name,
                        description: cat.description || '',
                        code: cat.code || '',
                        icon: cat.icon || '📦',
                        group: cat.group || 'makanan',
                        shopeeKat: cat.shopeeKat || 'B',
                        shopeeStarAdmin: cat.shopeeStarAdmin || 9.0,
                        tiktokGroup: cat.tiktokGroup || '1',
                        tiktokKomisi: cat.tiktokKomisi || 5.25,
                        sort_order: cat.sort_order ?? 999,
                        show_on_homepage: cat.show_on_homepage !== false,
                      });
                      setShowModal(true);
                    }}
                    className="px-3.5 py-2 bg-blue-600 hover:bg-blue-700 text-white rounded-xl text-xs font-bold inline-flex items-center gap-1.5 transition-colors"
                  >
                    <Edit size={14} /> Edit Kategori
                  </button>
                  <button
                    type="button"
                    onClick={() => {
                      setDetailCategory(null);
                      setSelectedDetailIds([]);
                      setMoveTargetCategory('');
                    }}
                    className="px-4 py-2 bg-slate-200 hover:bg-slate-300 text-slate-700 rounded-xl text-xs font-bold transition-colors"
                  >
                    Tutup
                  </button>
                </div>
              </div>
            </div>
          </div>
        );
      })()}
    </div>
  );
}
