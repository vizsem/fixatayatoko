'use client';

import { useEffect, useState, useMemo } from 'react';
import Link from 'next/link';
import { Store, Package, ArrowLeft, Loader2, Search } from 'lucide-react';
import { ChipFilter, ChipKey } from '@/components/ChipFilter';
import { supabase } from '@/lib/supabase';
import { cleanCategoryName, toCategorySlug, EXCLUDED_CATEGORY_NAMES } from '@/lib/format';

type PublicCategoryItem = {
  name: string;
  slug: string;
  icon: string;
  count: number;
  sort_order: number;
};

export default function AllCategoriesPage() {
  const [categories, setCategories] = useState<PublicCategoryItem[]>([]);
  const [loading, setLoading] = useState(true);
  const [activeChip, setActiveChip] = useState<ChipKey>('SEMUA');
  const [searchQuery, setSearchQuery] = useState('');

  const CATEGORY_CHIPS: { key: ChipKey; label: string }[] = [
    { key: 'SEMUA', label: 'Semua' },
    { key: 'PROMO', label: 'Promo' },
    { key: 'MAKANAN', label: 'Makanan' },
    { key: 'MINUMAN', label: 'Minuman' },
    { key: 'SEMBAKO', label: 'Sembako' },
  ];

  const getFallbackIcon = (slug: string) => {
    const icons: { [key: string]: string } = {
      makanan: '🍪',
      minuman: '🥤',
      sembako: '🍚',
      pokok: '🍚',
      promo: '🔥',
      bumbu: '🌶️',
      mie: '🍜',
      susu: '🥛',
      sabun: '🧼',
      kopi: '☕',
      teh: '🍵',
      snack: '🍿',
      kebersihan: '🧹',
      beras: '🌾',
      minyak: '🫙',
      gula: '🍬',
      rokok: '🚬',
      popok: '👶',
    };
    const found = Object.keys(icons).find((key) => slug.includes(key));
    return found ? icons[found] : '📦';
  };

  useEffect(() => {
    const fetchCategories = async () => {
      try {
        const [{ data: rows, error }, { data: masterCats }] = await Promise.all([
          supabase.from('products').select('category, raw_data, is_active').eq('is_active', true),
          supabase.from('categories').select('name, raw_data'),
        ]);

        if (error || !rows) {
          console.error('Gagal mengambil kategori:', error);
          return;
        }

        // Peta metadata (sort_order & icon) dari tabel categories agar sinkron dengan Beranda & Kasir
        const metaMap = new Map<string, { sort_order: number; icon?: string }>();
        for (const mc of (masterCats as any[]) || []) {
          const raw = mc.raw_data || {};
          const rawName = String(mc.name || raw.name || '').trim();
          if (!rawName) continue;
          const clean = cleanCategoryName(rawName).toLowerCase();
          const order = Number(raw.sort_order ?? 999);
          const existing = metaMap.get(clean);
          if (!existing || order < existing.sort_order) {
            metaMap.set(clean, {
              sort_order: order,
              icon: raw.icon || existing?.icon,
            });
          }
        }

        const grouped = new Map<string, PublicCategoryItem>();

        for (const doc of rows as any[]) {
          const raw = doc.raw_data || {};
          const isArchived =
            raw.isActive === false ||
            raw.isActive === 'false' ||
            raw.status === 'ARCHIVED';
          if (isArchived) continue;
          if (Boolean(raw.isParentOnly || raw.is_parent_only)) continue;

          const rawCat = String(doc.category || raw.Kategori || raw.kategori || raw.category || '').trim();
          if (!rawCat) continue;

          const clean = cleanCategoryName(rawCat);
          const normKey = clean.toLowerCase();
          if (!clean || EXCLUDED_CATEGORY_NAMES.has(normKey)) continue;

          const existing = grouped.get(normKey);
          if (existing) {
            existing.count += 1;
          } else {
            const slug = toCategorySlug(clean);
            const meta = metaMap.get(normKey);
            grouped.set(normKey, {
              name: clean,
              slug,
              icon: meta?.icon || getFallbackIcon(slug),
              count: 1,
              sort_order: meta?.sort_order ?? 999,
            });
          }
        }

        const formatted = Array.from(grouped.values()).sort(
          (a, b) => a.sort_order - b.sort_order || b.count - a.count || a.name.localeCompare(b.name, 'id-ID')
        );
        setCategories(formatted);
      } catch (error) {
        console.error('Gagal mengambil kategori:', error);
      } finally {
        setLoading(false);
      }
    };

    fetchCategories();
  }, []);

  const visibleCategories = useMemo(() => {
    const q = searchQuery.trim().toLowerCase();
    return categories.filter((cat) => {
      if (q && !cat.name.toLowerCase().includes(q)) return false;
      const lower = cat.name.toLowerCase();
      if (activeChip === 'SEMUA') return true;
      if (activeChip === 'MAKANAN') {
        return lower.includes('makanan') || lower.includes('mie') || lower.includes('biskuit') || lower.includes('snack') || lower.includes('roti');
      }
      if (activeChip === 'MINUMAN') {
        return lower.includes('minuman') || lower.includes('susu') || lower.includes('teh') || lower.includes('kopi') || lower.includes('air');
      }
      if (activeChip === 'SEMBAKO') {
        return lower.includes('sembako') || lower.includes('pokok') || lower.includes('beras') || lower.includes('gula') || lower.includes('minyak') || lower.includes('bumbu');
      }
      return true;
    });
  }, [categories, activeChip, searchQuery]);

  return (
    <div className="min-h-screen bg-slate-50 pb-14">
      <header className="bg-white border-b border-slate-200/80 sticky top-0 z-50">
        <div className="max-w-7xl mx-auto px-4 py-3.5 flex items-center justify-between gap-3">
          <div className="flex items-center gap-3">
            <Link href="/" className="p-2 hover:bg-slate-100 rounded-xl text-slate-600 transition-colors">
              <ArrowLeft size={20} />
            </Link>
            <div>
              <h1 className="text-sm font-extrabold tracking-tight text-emerald-700 leading-none">ATAYATOKO</h1>
              <span className="text-[11px] font-medium text-slate-400">Semua Kategori Produk</span>
            </div>
          </div>
          <Store className="text-emerald-600" size={22} />
        </div>
      </header>

      <div className="max-w-7xl mx-auto px-4 py-6 sm:py-8 space-y-5">
        <div className="flex flex-col sm:flex-row sm:items-end justify-between gap-4">
          <div>
            <h2 className="text-2xl sm:text-3xl font-extrabold text-slate-900 tracking-tight leading-tight">
              Jelajahi <span className="text-emerald-600">Kategori Toko</span>
            </h2>
            <p className="text-xs sm:text-sm text-slate-500 mt-1">
              Urutan dan stok kategori tersinkron langsung dengan etalase &amp; gudang toko.
            </p>
          </div>

          <div className="relative w-full sm:w-72">
            <Search size={16} className="absolute left-3.5 top-1/2 -translate-y-1/2 text-slate-400" />
            <input
              type="text"
              value={searchQuery}
              onChange={(e) => setSearchQuery(e.target.value)}
              placeholder="Cari kategori..."
              className="w-full pl-10 pr-4 py-2.5 bg-white border border-slate-200 rounded-xl text-xs sm:text-sm font-medium outline-none focus:border-emerald-500 shadow-2xs"
            />
          </div>
        </div>

        <ChipFilter items={CATEGORY_CHIPS} value={activeChip} onChange={setActiveChip} />

        {loading ? (
          <div className="flex flex-col items-center py-20 text-slate-400">
            <Loader2 className="animate-spin mb-3 text-emerald-600" size={32} />
            <p className="font-medium text-xs text-slate-500">Memuat kategori toko...</p>
          </div>
        ) : (
          <div className="grid grid-cols-2 sm:grid-cols-3 md:grid-cols-4 gap-3 sm:gap-4">
            {(activeChip === 'SEMUA' || activeChip === 'PROMO') && !searchQuery.trim() && (
              <Link
                href="/kategori/promo"
                className="bg-rose-50 border border-rose-200/80 rounded-2xl p-5 text-center shadow-2xs hover:shadow-md transition-all active:scale-[0.98] flex flex-col items-center justify-center"
              >
                <div className="w-14 h-14 sm:w-16 sm:h-16 bg-rose-600 rounded-2xl flex items-center justify-center mb-3 text-2xl sm:text-3xl shadow-sm">
                  🔥
                </div>
                <h2 className="text-sm font-bold text-rose-700">Produk Promo</h2>
                <span className="mt-1.5 text-[11px] font-semibold text-rose-600 bg-white px-2.5 py-0.5 rounded-full border border-rose-200">
                  Diskon Spesial
                </span>
              </Link>
            )}

            {visibleCategories.map((cat) => (
              <Link
                key={cat.slug}
                href={`/kategori/${cat.slug}`}
                className="bg-white border border-slate-200/80 rounded-2xl p-5 text-center shadow-2xs hover:shadow-md hover:border-emerald-400/60 transition-all active:scale-[0.98] group flex flex-col items-center justify-center"
              >
                <div className="w-14 h-14 sm:w-16 sm:h-16 bg-slate-50 group-hover:bg-emerald-50 rounded-2xl flex items-center justify-center mb-3 transition-colors border border-slate-100">
                  <span className="text-2xl sm:text-3xl group-hover:scale-110 transition-transform">
                    {cat.icon}
                  </span>
                </div>
                <h2 className="text-sm font-bold tracking-tight text-slate-800 group-hover:text-emerald-700 line-clamp-1 capitalize">
                  {cat.name}
                </h2>
                <span className="mt-1.5 text-[11px] font-semibold text-slate-500 bg-slate-100 px-2.5 py-0.5 rounded-full tabular-nums">
                  {cat.count} produk
                </span>
              </Link>
            ))}

            {visibleCategories.length === 0 && activeChip !== 'PROMO' && (
              <div className="col-span-full py-12 text-center bg-white rounded-2xl border border-slate-200/80">
                <Package size={28} className="mx-auto text-slate-300 mb-2" />
                <p className="text-sm font-bold text-slate-700">Kategori tidak ditemukan</p>
                <p className="text-xs text-slate-400 mt-1">Coba kata kunci atau filter lain.</p>
              </div>
            )}
          </div>
        )}
      </div>
    </div>
  );
}
