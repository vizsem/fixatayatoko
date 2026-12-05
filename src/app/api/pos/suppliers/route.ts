import { NextResponse } from 'next/server';
import { authenticatePosRequest } from '@/lib/pos-api-auth';
import { getSuppliers } from '@/lib/actions/supplier.actions';

export const dynamic = 'force-dynamic';

/**
 * GET /api/pos/suppliers
 * Mengambil daftar supplier untuk pembuatan PO dari aplikasi Android/Desktop.
 */
export async function GET(req: Request) {
  const auth = await authenticatePosRequest(req);
  if (!auth.ok) return auth.response;

  try {
    const suppliers = await getSuppliers(auth.token);
    return NextResponse.json({
      ok: true,
      suppliers: suppliers.map((s) => ({
        id: s.id,
        name: s.name,
        phone: s.phone || '',
        address: s.address || '',
        contactName: '',
        totalOrders: s._count?.purchaseOrders || 0,
      })),
    });
  } catch (err: any) {
    return NextResponse.json(
      { error: err?.message || 'Gagal mengambil daftar supplier' },
      { status: 500 }
    );
  }
}

