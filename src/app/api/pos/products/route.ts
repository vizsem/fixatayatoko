import { NextResponse } from 'next/server';
import { supabaseAdmin } from '@/lib/supabase';
import { authenticatePosRequest } from '@/lib/pos-api-auth';
import { cleanCategoryName } from '@/lib/format';

export const dynamic = 'force-dynamic';

/**
 * GET /api/pos/products
 * Mengambil seluruh katalog produk aktif, kategori terurut, dan gudang
 * untuk sinkronisasi database lokal SQLite di aplikasi kasir desktop.
 */
export async function GET(req: Request) {
  const auth = await authenticatePosRequest(req);
  if (!auth.ok) return auth.response;

  try {
    const url = new URL(req.url);
    const lookupBarcode = (url.searchParams.get('barcode') || '').trim();
    const lookupNoZero = lookupBarcode.replace(/^0+/, '');

    const products: any[] = [];
    let from = 0;
    const pageSize = 1000;

    while (true) {
      const { data, error } = await supabaseAdmin
        .from('products')
        .select('id, name, sku, barcode, category, price, cost_price, stock, unit, image_url, raw_data, is_active, updated_at')
        .eq('is_active', true)
        .range(from, from + pageSize - 1);

      if (error) {
        return NextResponse.json({ error: error.message }, { status: 500 });
      }
      if (!data || data.length === 0) break;

      for (const p of data as any[]) {
        const raw = (p.raw_data && typeof p.raw_data === 'object') ? p.raw_data : {};
        const isArchived =
          raw.isActive === false ||
          raw.status === 'ARCHIVED' ||
          raw.status === 'archived';
        if (isArchived || raw.isParentOnly === true) continue;

        const rawCategory = p.category || raw.Kategori || raw.kategori || raw.category || 'Lainnya';
        const category = cleanCategoryName(String(rawCategory)) || 'Lainnya';
        const basePrice = Number(p.price ?? raw.price ?? raw.Ecer ?? 0);
        const costPrice = Number(p.cost_price ?? raw.costPrice ?? raw.Modal ?? 0);
        const wholesalePrice = Number(raw.wholesalePrice ?? raw.Grosir ?? 0);
        const minWholesale = Number(raw.minWholesale ?? raw.Min_Grosir ?? 10);
        const stock = Number(p.stock ?? raw.stock ?? raw.Stok ?? 0);
        const unit = String(p.unit || raw.unit || raw.Satuan || 'PCS');

        const units = Array.isArray(raw.units)
          ? raw.units.map((u: any) => ({
              code: String(u.code || u.unit || unit),
              contains: Number(u.contains || 1),
              price: Number(u.price || 0),
              wholesalePrice: Number(u.wholesalePrice || 0),
              minWholesale: Number(u.minWholesale || 0),
              barcode: String(u.barcode || u.Barcode || u.kode_barcode || '').trim(),
              tiers: Array.isArray(u.tiers) ? u.tiers : [],
            }))
          : [];

        const unitBarcodeFallback = units.find((u: any) => u.barcode)?.barcode || '';

        const tiers = Array.isArray(raw.tiers)
          ? raw.tiers.map((t: any) => ({
              minQty: Number(t.minQty ?? t.min ?? 0),
              price: Number(t.price ?? 0),
            }))
          : [];

        const rawStockMap =
          raw.stockByWarehouse && typeof raw.stockByWarehouse === 'object'
            ? Object.fromEntries(
                Object.entries(raw.stockByWarehouse).map(([k, v]) => [String(k), Number(v || 0)])
              )
            : { 'gudang-utama': stock };

        const rawBarcode = String(p.barcode || raw.barcode || raw.Barcode || raw.kode_barcode || unitBarcodeFallback || '').trim();
        products.push({
          id: String(p.id),
          name: String(p.name || raw.name || raw.Nama || ''),
          sku: String(p.sku || raw.sku || ''),
          barcode: String(rawBarcode || p.sku || '').trim(),
          hasRealBarcode: Boolean(rawBarcode),
          category,
          price: basePrice,
          costPrice,
          wholesalePrice,
          minWholesale,
          stock,
          stockByWarehouse: rawStockMap,
          unit,
          units,
          tiers,
          location: String(raw.Lokasi || raw.location || '').trim(),
          expiredDate: String(raw.expiredDate || raw.Expired || '').trim(),
          isHppLocked: Boolean(raw.isHppLocked),
          parentId: raw.parentId ? String(raw.parentId) : null,
          variantName: raw.variantName ? String(raw.variantName) : null,
          imageUrl: String(p.image_url || raw.image || raw.Link_Foto || ''),
          updatedAt: p.updated_at || null,
        });
      }

      if (data.length < pageSize) break;
      from += pageSize;
    }

    if (lookupBarcode) {
      const qLower = lookupBarcode.toLowerCase();
      const qNoZeroLower = lookupNoZero.toLowerCase();
      const matchesCode = (rawCode: string) => {
        const parts = rawCode.split(/[,;\s]+/).map((s) => s.trim().toLowerCase()).filter(Boolean);
        return parts.some((c) => c === qLower || (/^\d{8,}$/.test(c) && /^\d{8,}$/.test(qLower) && c.replace(/^0+/, '') === qNoZeroLower));
      };
      const matched = products.filter(
        (prod) =>
          matchesCode(prod.barcode) ||
          matchesCode(prod.sku) ||
          (Array.isArray(prod.units) && prod.units.some((u: any) => matchesCode(String(u.barcode || ''))))
      );
      return NextResponse.json({
        ok: true,
        products: matched,
      });
    }

    const [{ data: catRows }, { data: warehouseRows }] = await Promise.all([
      supabaseAdmin.from('categories').select('id, name, raw_data'),
      supabaseAdmin.from('warehouses').select('id, name, is_active, raw_data').order('name', { ascending: true }),
    ]);

    const categories = (catRows || [])
      .map((c: any) => {
        const raw = (c.raw_data && typeof c.raw_data === 'object') ? c.raw_data : {};
        return {
          id: String(c.id),
          name: cleanCategoryName(String(c.name || raw.name || '')),
          icon: String(raw.icon || '📦'),
          sortOrder: Number(raw.sort_order ?? 999),
        };
      })
      .filter((c) => c.name.length > 0)
      .sort((a, b) => a.sortOrder - b.sortOrder || a.name.localeCompare(b.name));

    const warehouses = (warehouseRows || [])
      .filter((w: any) => w.is_active !== false && w.raw_data?.isActive !== false)
      .map((w: any) => ({
        id: String(w.id),
        name: String(w.name || w.raw_data?.name || w.id),
      }));

    return NextResponse.json({
      ok: true,
      syncedAt: new Date().toISOString(),
      count: products.length,
      products,
      categories,
      warehouses: warehouses.length > 0 ? warehouses : [{ id: 'gudang-utama', name: 'Gudang Utama' }],
    });
  } catch (err: any) {
    return NextResponse.json(
      { error: err?.message || 'Gagal mengambil katalog produk POS' },
      { status: 500 }
    );
  }
}

