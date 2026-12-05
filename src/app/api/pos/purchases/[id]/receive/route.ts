import { NextResponse } from 'next/server';
import { authenticatePosRequest } from '@/lib/pos-api-auth';
import { receivePurchaseOrder } from '@/lib/actions/purchase.actions';

/**
 * POST /api/pos/purchases/[id]/receive
 * Memproses penerimaan barang PO dari Android APK (Staf Gudang / Admin).
 */
export async function POST(
  req: Request,
  context: { params: Promise<{ id: string }> }
) {
  const auth = await authenticatePosRequest(req);
  if (!auth.ok) return auth.response;

  try {
    const { id } = await context.params;
    const body = await req.json().catch(() => ({}));
    const warehouseId = String(body?.warehouseId || 'gudang-utama');
    const batchNumber = body?.batchNumber ? String(body.batchNumber) : undefined;
    const expiryDate = body?.expiryDate ? String(body.expiryDate) : undefined;
    const receivedItems = Array.isArray(body?.receivedItems)
      ? body.receivedItems.map((it: any) => ({
          itemId: String(it.itemId),
          quantityBase: Number(it.quantityBase || 0),
          productId: it.productId ? String(it.productId) : undefined,
        }))
      : undefined;

    const result = await receivePurchaseOrder(
      id,
      warehouseId,
      batchNumber,
      expiryDate,
      receivedItems,
      auth.token
    );

    if (!result.success) {
      return NextResponse.json(
        { error: result.error || 'Gagal menerima barang PO' },
        { status: 400 }
      );
    }

    return NextResponse.json({
      ok: true,
      warning: (result as any).warning,
      data: (result as any).data,
    });
  } catch (err: any) {
    return NextResponse.json(
      { error: err?.message || 'Gagal memproses penerimaan PO' },
      { status: 500 }
    );
  }
}

