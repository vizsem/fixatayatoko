import { NextResponse } from 'next/server';
import { supabaseAdmin } from '@/lib/supabase';
import { authenticatePosRequest } from '@/lib/pos-api-auth';
import { simpanTransaksiKasir, type TransaksiKasirInput } from '@/lib/actions/cashier.actions';

export const dynamic = 'force-dynamic';

/**
 * GET /api/pos/orders
 * Mengambil 50 transaksi kasir terbaru untuk tab Riwayat Transaksi di desktop.
 */
export async function GET(req: Request) {
  const auth = await authenticatePosRequest(req);
  if (!auth.ok) return auth.response;

  try {
    const { data, error } = await supabaseAdmin
      .from('orders')
      .select('id, total_amount, status, payment_method, created_at, raw_data')
      .order('created_at', { ascending: false })
      .limit(50);

    if (error) {
      return NextResponse.json({ error: error.message }, { status: 500 });
    }

    const orders = (data || [])
      .filter((o: any) => {
        const raw = o.raw_data || {};
        return raw.source === 'CASHIER' || raw.channel === 'OFFLINE';
      })
      .map((o: any) => {
        const raw = o.raw_data || {};
        return {
          orderId: String(o.id),
          receiptNo: String(raw.receiptNo || o.id),
          total: Number(o.total_amount ?? raw.total ?? 0),
          subtotal: Number(raw.subtotal ?? o.total_amount ?? 0),
          status: String(o.status || raw.status || 'SELESAI'),
          paymentMethod: String(o.payment_method || raw.paymentMethod || 'TUNAI'),
          payAmount: Number(raw.payAmount ?? 0),
          changeAmount: Number(raw.changeAmount ?? 0),
          customerName: String(raw.customerName || 'Pelanggan Umum'),
          items: Array.isArray(raw.items) ? raw.items : [],
          createdAt: o.created_at || raw.createdAt || null,
        };
      });

    return NextResponse.json({ ok: true, orders });
  } catch (err: any) {
    return NextResponse.json(
      { error: err?.message || 'Gagal mengambil riwayat order POS' },
      { status: 500 }
    );
  }
}

/**
 * POST /api/pos/orders
 * Menyimpan transaksi kasir dari desktop Flutter (termasuk sync antrean offline).
 * Idempoten berdasarkan orderId: bila orderId sudah tercatat di DB, tidak memotong stok lagi.
 */
export async function POST(req: Request) {
  const auth = await authenticatePosRequest(req);
  if (!auth.ok) return auth.response;

  try {
    const body = await req.json();
    const orderId = String(body?.orderId || body?.id || '').trim();
    const items = Array.isArray(body?.items) ? body.items : [];

    if (!orderId) {
      return NextResponse.json({ error: 'orderId wajib diisi' }, { status: 400 });
    }
    if (items.length === 0) {
      return NextResponse.json({ error: 'Keranjang kosong' }, { status: 400 });
    }

    // Cek idempotency agar retry saat koneksi putus tidak membuat order ganda
    const { data: existing } = await supabaseAdmin
      .from('orders')
      .select('id')
      .eq('id', orderId)
      .maybeSingle();

    if (existing) {
      return NextResponse.json({
        ok: true,
        duplicate: true,
        data: { orderId },
      });
    }

    const input: TransaksiKasirInput = {
      orderId,
      receiptNo: body.receiptNo ? String(body.receiptNo) : orderId,
      dailySeq: Number(body.dailySeq || 0) || undefined,
      items: items.map((it: any) => ({
        id: String(it.id),
        name: it.name ? String(it.name) : undefined,
        price: Number(it.price || 0),
        originalPrice: Number(it.originalPrice ?? it.price ?? 0),
        quantity: Number(it.quantity || 1),
        unit: it.unit ? String(it.unit) : 'PCS',
        contains: Number(it.contains || 1),
      })),
      subtotal: Number(body.subtotal ?? body.total ?? 0),
      shippingCost: Number(body.shippingCost || 0),
      total: Number(body.total ?? 0),
      paymentMethod: String(body.paymentMethod || 'TUNAI'),
      transactionType: String(body.transactionType || 'CASH'),
      deliveryMethod: String(body.deliveryMethod || 'AMBIL_SENDIRI'),
      status: String(body.status || 'SELESAI'),
      customerName: String(body.customerName || 'Pelanggan Umum'),
      customerPhone: body.customerPhone ? String(body.customerPhone) : undefined,
      userId: auth.identity.userId,
      payAmount: Number(body.payAmount ?? body.total ?? 0),
      changeAmount: Number(body.changeAmount ?? 0),
      shiftId: body.shiftId ? String(body.shiftId) : null,
      warehouseId: String(body.warehouseId || 'gudang-utama'),
      warehouseName: String(body.warehouseName || 'Gudang Utama'),
    };

    const result = await simpanTransaksiKasir(input, auth.token);
    if (!result.success) {
      return NextResponse.json(
        { error: result.error || 'Gagal menyimpan transaksi kasir' },
        { status: 400 }
      );
    }

    return NextResponse.json({
      ok: true,
      duplicate: false,
      data: result.data,
    });
  } catch (err: any) {
    return NextResponse.json(
      { error: err?.message || 'Gagal memproses transaksi POS' },
      { status: 500 }
    );
  }
}

