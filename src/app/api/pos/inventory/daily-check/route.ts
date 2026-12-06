import { NextResponse } from 'next/server';
import { supabaseAdmin } from '@/lib/supabase';
import { authenticatePosRequest } from '@/lib/pos-api-auth';

export const dynamic = 'force-dynamic';

/** Awal hari ini dalam WIB (UTC+7) sebagai ISO string. */
function getWibTodayStartIso(): string {
  const now = new Date();
  const wibOffsetMs = 7 * 3600 * 1000;
  const wibNow = new Date(now.getTime() + wibOffsetMs);
  wibNow.setUTCHours(0, 0, 0, 0);
  return new Date(wibNow.getTime() - wibOffsetMs).toISOString();
}

/**
 * GET /api/pos/inventory/daily-check?warehouseId=...
 * Mengembalikan daftar productId yang sudah dicek hari ini (WIB) untuk gudang tertentu.
 */
export async function GET(req: Request) {
  const auth = await authenticatePosRequest(req);
  if (!auth.ok) return auth.response;

  try {
    const url = new URL(req.url);
    const warehouseId = url.searchParams.get('warehouseId') || 'gudang-utama';
    const todayIso = getWibTodayStartIso();

    const { data, error } = await supabaseAdmin
      .from('inventory_logs')
      .select('id, product_id, product_name, quantity, note, created_at, raw_data')
      .gte('created_at', todayIso)
      .order('created_at', { ascending: false })
      .limit(500);

    if (error) {
      return NextResponse.json({ error: error.message }, { status: 500 });
    }

    const checkedMap: Record<string, { physicalStock: number; diff: number; checkedAt: string; checkedBy: string }> = {};
    for (const row of (data || []) as any[]) {
      const raw = (row.raw_data && typeof row.raw_data === 'object') ? row.raw_data : {};
      const isDaily = row.type === 'DAILY_CHECK' || raw.source === 'daily_check_apk';
      if (!isDaily) continue;
      const rowWh = String(raw.warehouseId || 'gudang-utama');
      if (rowWh !== warehouseId) continue;
      const pid = String(row.product_id || raw.productId || '');
      if (pid && !checkedMap[pid]) {
        checkedMap[pid] = {
          physicalStock: Number(raw.physicalStock ?? 0),
          diff: Number(row.quantity ?? raw.diff ?? 0),
          checkedAt: String(row.created_at || ''),
          checkedBy: String(raw.checkedBy || ''),
        };
      }
    }

    return NextResponse.json({
      ok: true,
      warehouseId,
      checkedByProductId: checkedMap,
    });
  } catch (err: any) {
    return NextResponse.json(
      { error: err?.message || 'Gagal memuat status daily check' },
      { status: 500 }
    );
  }
}

/**
 * POST /api/pos/inventory/daily-check
 * Menyimpan hasil cek fisik stok harian per gudang & menyesuaikan stok sistem.
 */
export async function POST(req: Request) {
  const auth = await authenticatePosRequest(req);
  if (!auth.ok) return auth.response;

  try {
    const body = await req.json();
    const productId = String(body?.productId || '').trim();
    const warehouseId = String(body?.warehouseId || 'gudang-utama').trim();
    const physicalStock = Number(body?.physicalStock);
    const notes = String(body?.notes || '').trim();

    if (!productId || Number.isNaN(physicalStock) || physicalStock < 0) {
      return NextResponse.json(
        { error: 'productId dan physicalStock (>= 0) wajib valid' },
        { status: 400 }
      );
    }

    const { data: prod, error: fetchErr } = await supabaseAdmin
      .from('products')
      .select('id, name, sku, stock, raw_data')
      .eq('id', productId)
      .single();

    if (fetchErr || !prod) {
      return NextResponse.json({ error: 'Produk tidak ditemukan' }, { status: 404 });
    }

    const raw = (prod.raw_data && typeof prod.raw_data === 'object') ? { ...prod.raw_data } : {};
    const stockByWarehouse: Record<string, number> =
      raw.stockByWarehouse && typeof raw.stockByWarehouse === 'object'
        ? Object.fromEntries(
            Object.entries(raw.stockByWarehouse).map(([k, v]) => [String(k), Number(v || 0)])
          )
        : { 'gudang-utama': Number(prod.stock || 0) };

    const systemStock = Number(
      stockByWarehouse[warehouseId] ?? (warehouseId === 'gudang-utama' ? Number(prod.stock || 0) : 0)
    );
    const diff = physicalStock - systemStock;

    stockByWarehouse[warehouseId] = physicalStock;
    const nextTotalStock = Object.values(stockByWarehouse).reduce((sum, v) => sum + Number(v || 0), 0);
    raw.stockByWarehouse = stockByWarehouse;
    raw.stock = nextTotalStock;
    raw.Stok = nextTotalStock;

    const nowIso = new Date().toISOString();
    const { error: updateErr } = await supabaseAdmin
      .from('products')
      .update({
        stock: nextTotalStock,
        raw_data: raw,
        updated_at: nowIso,
      })
      .eq('id', productId);

    if (updateErr) {
      return NextResponse.json({ error: updateErr.message }, { status: 500 });
    }

    const checkedBy = auth.identity.email || auth.identity.userId;
    await supabaseAdmin.from('inventory_logs').insert({
      product_id: productId,
      product_name: prod.name || 'Produk',
      type: 'DAILY_CHECK',
      quantity: diff,
      note: notes || `Daily Check (${warehouseId}): Sistem ${systemStock} → Fisik ${physicalStock}`,
      created_at: nowIso,
      raw_data: {
        source: 'daily_check_apk',
        productId,
        sku: prod.sku || '',
        warehouseId,
        systemStock,
        physicalStock,
        diff,
        checkedBy,
      },
    });

    return NextResponse.json({
      ok: true,
      productId,
      warehouseId,
      systemStock,
      physicalStock,
      diff,
      totalStock: nextTotalStock,
      checkedAt: nowIso,
      checkedBy,
    });
  } catch (err: any) {
    return NextResponse.json(
      { error: err?.message || 'Gagal menyimpan daily check' },
      { status: 500 }
    );
  }
}

