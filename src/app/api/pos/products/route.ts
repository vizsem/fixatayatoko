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

    const activeCategoryCounts = new Map<string, { name: string; count: number }>();
    for (const prod of products) {
      const cname = String(prod.category || '').trim();
      if (!cname || cname.toUpperCase() === 'SEMUA') continue;
      const key = cname.toLowerCase();
      const prev = activeCategoryCounts.get(key);
      if (prev) prev.count += 1;
      else activeCategoryCounts.set(key, { name: cname, count: 1 });
    }

    const metaMap = new Map<string, { id: string; icon: string; sortOrder: number }>();
    for (const c of (catRows || []) as any[]) {
      const raw = (c.raw_data && typeof c.raw_data === 'object') ? c.raw_data : {};
      const clean = cleanCategoryName(String(c.name || raw.name || ''));
      if (!clean) continue;
      const key = clean.toLowerCase();
      if (!metaMap.has(key)) {
        metaMap.set(key, {
          id: String(c.id),
          icon: String(raw.icon || '📦'),
          sortOrder: Number(raw.sort_order ?? 999),
        });
      }
    }

    // Hanya kirim kategori yang benar-benar memiliki produk aktif (Web & Kasir)
    const categories = Array.from(activeCategoryCounts.entries())
      .map(([key, info]) => {
        const meta = metaMap.get(key);
        return {
          id: meta?.id || `cat_${key}`,
          name: info.name,
          icon: meta?.icon || '📦',
          sortOrder: meta?.sortOrder ?? 999,
          activeCount: info.count,
        };
      })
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

/**
 * POST /api/pos/products
 * Tambah produk baru cepat dari APK Admin Rak.
 */
export async function POST(req: Request) {
  const auth = await authenticatePosRequest(req);
  if (!auth.ok) return auth.response;

  try {
    const body = await req.json();
    const name = String(body?.name || '').trim();
    const unit = String(body?.unit || 'PCS').trim().toUpperCase() || 'PCS';
    const category = cleanCategoryName(String(body?.category || 'Umum').trim()) || 'Umum';
    const barcode = String(body?.barcode || '').trim();
    const rawSku = String(body?.sku || '').trim();
    const price = Math.max(0, Number(body?.price || 0));
    const costPrice = Math.max(0, Number(body?.costPrice || 0));
    const initialStock = Math.max(0, Number(body?.initialStock || 0));
    const location = String(body?.location || '').trim();
    const warehouseId = String(body?.warehouseId || 'gudang-utama').trim() || 'gudang-utama';

    if (!name) {
      return NextResponse.json({ error: 'Nama produk wajib diisi' }, { status: 400 });
    }

    if (barcode) {
      const { data: dupRows } = await supabaseAdmin
        .from('products')
        .select('id, name')
        .or(
          `barcode.eq.${barcode},raw_data->>barcode.eq.${barcode},raw_data->>Barcode.eq.${barcode},raw_data.cs.{"units":[{"barcode":"${barcode}"}]},raw_data.cs.{"units":[{"Barcode":"${barcode}"}]}`
        )
        .limit(2);

      if (dupRows && dupRows.length > 0) {
        const conflict = dupRows[0] as any;
        return NextResponse.json(
          { error: `Barcode "${barcode}" sudah dipakai oleh produk "${conflict.name || conflict.id}"` },
          { status: 409 }
        );
      }
    }

    const nowIso = new Date().toISOString();
    const id = `PRD-${Date.now()}-${Math.random().toString(36).slice(2, 6).toUpperCase()}`;
    const sku = rawSku || `SKU-${Date.now().toString().slice(-6)}`;
    const units = [
      {
        code: unit,
        contains: 1,
        price,
        wholesalePrice: 0,
        minWholesale: 0,
        barcode,
        tiers: [],
      },
    ];
    const stockByWarehouse: Record<string, number> = { [warehouseId]: initialStock };
    const rawData = {
      id,
      name,
      Nama: name,
      sku,
      barcode: barcode || undefined,
      Barcode: barcode || undefined,
      category,
      Kategori: category,
      unit,
      Satuan: unit,
      price,
      Ecer: price,
      costPrice,
      Modal: costPrice,
      stock: initialStock,
      Stok: initialStock,
      stockByWarehouse,
      Lokasi: location,
      location,
      units,
      isActive: true,
      source: 'admin_rak_apk',
      createdBy: auth.identity.email || auth.identity.userId,
    };

    const { error: insertErr } = await supabaseAdmin.from('products').insert({
      id,
      name,
      sku,
      barcode: barcode || null,
      category,
      price,
      cost_price: costPrice,
      stock: initialStock,
      unit,
      is_active: true,
      raw_data: rawData,
      created_at: nowIso,
      updated_at: nowIso,
    });

    if (insertErr) {
      return NextResponse.json({ error: insertErr.message }, { status: 500 });
    }

    if (initialStock > 0) {
      try {
        await supabaseAdmin.from('inventory_logs').insert({
          product_id: id,
          product_name: name,
          type: 'IN',
          quantity: initialStock,
          note: `Stok awal produk baru (${warehouseId})`,
          created_at: nowIso,
          raw_data: {
            source: 'admin_rak_apk',
            productId: id,
            sku,
            warehouseId,
            quantity: initialStock,
          },
        });
      } catch {
        // Abaikan jika log opsional gagal
      }
    }

    return NextResponse.json({
      ok: true,
      product: {
        id,
        name,
        sku,
        barcode: barcode || sku,
        hasRealBarcode: Boolean(barcode),
        category,
        price,
        costPrice,
        wholesalePrice: 0,
        minWholesale: 10,
        stock: initialStock,
        stockByWarehouse,
        unit,
        units,
        tiers: [],
        location,
        expiredDate: '',
        isHppLocked: false,
        parentId: null,
        variantName: null,
        imageUrl: '',
        updatedAt: nowIso,
      },
    });
  } catch (err: any) {
    return NextResponse.json(
      { error: err?.message || 'Gagal menambah produk baru' },
      { status: 500 }
    );
  }
}

