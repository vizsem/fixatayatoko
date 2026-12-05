import { NextResponse } from 'next/server';
import { authenticatePosRequest } from '@/lib/pos-api-auth';
import { createPurchaseOrder, getPurchaseOrders } from '@/lib/actions/purchase.actions';
import { ActionAuthError } from '@/lib/actions/session';

export const dynamic = 'force-dynamic';

/**
 * GET /api/pos/purchases
 * Mengambil daftar PO Supplier (dapat difilter dengan ?status=...).
 */
export async function GET(req: Request) {
  const auth = await authenticatePosRequest(req);
  if (!auth.ok) return auth.response;

  try {
    const { searchParams } = new URL(req.url);
    const status = searchParams.get('status') || undefined;
    const supplierId = searchParams.get('supplierId') || undefined;

    const orders = await getPurchaseOrders({ status, supplierId }, auth.token);
    return NextResponse.json({ ok: true, purchases: orders });
  } catch (err: any) {
    return NextResponse.json(
      { error: err?.message || 'Gagal mengambil daftar PO' },
      { status: 500 }
    );
  }
}

/**
 * POST /api/pos/purchases
 * Membuat PO Supplier baru dari Android APK / Desktop.
 */
export async function POST(req: Request) {
  const auth = await authenticatePosRequest(req);
  if (!auth.ok) return auth.response;

  try {
    const body = await req.json();
    const supplierId = String(body?.supplierId || '').trim();
    const items = Array.isArray(body?.items) ? body.items : [];

    if (!supplierId) {
      return NextResponse.json({ error: 'Supplier wajib dipilih' }, { status: 400 });
    }
    if (items.length === 0) {
      return NextResponse.json({ error: 'Daftar barang PO tidak boleh kosong' }, { status: 400 });
    }

    const result = await createPurchaseOrder(
      {
        supplierId,
        createdById: auth.identity.userId,
        notes: body?.notes ? String(body.notes) : undefined,
        items: items.map((it: any) => ({
          productId: String(it.productId || it.id),
          quantity: Number(it.quantity || 1),
          unitPrice: Number(it.unitPrice ?? it.costPrice ?? 0),
          unit: it.unit ? String(it.unit) : undefined,
        })),
        autoReceive: Boolean(body?.autoReceive),
        warehouseId: body?.warehouseId ? String(body.warehouseId) : 'gudang-utama',
        expiryDate: body?.expiryDate ? String(body.expiryDate) : undefined,
        paymentStatus: body?.paymentStatus ? String(body.paymentStatus) : 'HUTANG',
        paymentMethod: body?.paymentMethod ? String(body.paymentMethod) : 'TRANSFER',
        paidAmount: body?.paidAmount !== undefined ? Number(body.paidAmount) : undefined,
      },
      auth.token
    );

    if (!result.success) {
      return NextResponse.json(
        { error: result.error || 'Gagal membuat PO' },
        { status: 400 }
      );
    }

    return NextResponse.json({
      ok: true,
      warning: result.warning,
      data: result.data,
    });
  } catch (err: any) {
    if (err instanceof ActionAuthError) {
      return NextResponse.json(
        { error: 'Hanya Admin/Owner yang dapat membuat PO baru', code: err.code },
        { status: 403 }
      );
    }
    return NextResponse.json(
      { error: err?.message || 'Gagal membuat PO' },
      { status: 500 }
    );
  }
}

