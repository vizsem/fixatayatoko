import { NextResponse } from 'next/server';
import { supabaseAdmin } from '@/lib/supabase';
import { authenticatePosRequest } from '@/lib/pos-api-auth';

export const dynamic = 'force-dynamic';

/**
 * PATCH /api/pos/products/[id]/pricing
 * Memperbarui HPP, harga ecer/grosir, satuan (units), lokasi rak (Lokasi),
 * dan tanggal expired dari APK Admin Rak.
 * Edit HPP/harga dibatasi untuk role admin/owner; lokasi rak & expired boleh untuk staf.
 */
export async function PATCH(
  req: Request,
  context: { params: Promise<{ id: string }> }
) {
  const auth = await authenticatePosRequest(req);
  if (!auth.ok) return auth.response;

  try {
    const { id: productId } = await context.params;
    const body = await req.json();

    const hasPricingFields =
      body.costPrice !== undefined ||
      body.price !== undefined ||
      body.wholesalePrice !== undefined ||
      body.minWholesale !== undefined ||
      body.units !== undefined;

    const role = String(auth.identity.role || '').toLowerCase();
    const isAdmin = role === 'admin' || role === 'owner' || role === 'superadmin';

    if (hasPricingFields && !isAdmin) {
      return NextResponse.json(
        { error: 'Hanya Admin/Owner yang dapat mengubah HPP dan Harga Jual' },
        { status: 403 }
      );
    }

    const { data: prod, error: fetchErr } = await supabaseAdmin
      .from('products')
      .select('id, price, cost_price, raw_data')
      .eq('id', productId)
      .single();

    if (fetchErr || !prod) {
      return NextResponse.json({ error: 'Produk tidak ditemukan' }, { status: 404 });
    }

    const raw = (prod.raw_data && typeof prod.raw_data === 'object') ? { ...prod.raw_data } : {};
    const oldCost = Number(prod.cost_price ?? raw.costPrice ?? raw.Modal ?? 0);
    const updatePayload: Record<string, any> = {
      updated_at: new Date().toISOString(),
    };

    if (body.costPrice !== undefined) {
      const nextCost = Number(body.costPrice || 0);
      if (raw.isHppLocked && nextCost !== oldCost) {
        return NextResponse.json(
          { error: 'HPP produk ini sedang dikunci (Lock HPP aktif)' },
          { status: 400 }
        );
      }
      updatePayload.cost_price = nextCost;
      raw.costPrice = nextCost;
      raw.Modal = nextCost;
    }

    if (body.price !== undefined) {
      const nextPrice = Number(body.price || 0);
      updatePayload.price = nextPrice;
      raw.price = nextPrice;
      raw.Ecer = nextPrice;
    }

    if (body.wholesalePrice !== undefined) {
      const nextWholesale = Number(body.wholesalePrice || 0);
      raw.wholesalePrice = nextWholesale;
      raw.Grosir = nextWholesale;
    }

    if (body.minWholesale !== undefined) {
      const nextMin = Math.max(1, Number(body.minWholesale || 1));
      raw.minWholesale = nextMin;
      raw.Min_Grosir = nextMin;
    }

    if (Array.isArray(body.units)) {
      raw.units = body.units.map((u: any) => ({
        code: String(u?.code || 'PCS').trim().toUpperCase(),
        contains: Number(u?.contains || 1),
        price: Number(u?.price || 0),
        wholesalePrice: Number(u?.wholesalePrice || 0),
        minWholesale: Number(u?.minWholesale || 0),
        barcode: String(u?.barcode || '').trim(),
        tiers: Array.isArray(u?.tiers) ? u.tiers : [],
      }));
    }

    if (body.location !== undefined) {
      const loc = String(body.location || '').trim();
      raw.Lokasi = loc;
      raw.location = loc;
    }

    if (body.expiredDate !== undefined) {
      const exp = String(body.expiredDate || '').trim();
      if (exp) {
        raw.expiredDate = exp;
        raw.Expired = exp;
      } else {
        delete raw.expiredDate;
        delete raw.Expired;
      }
    }

    updatePayload.raw_data = raw;

    const { error: updateErr } = await supabaseAdmin
      .from('products')
      .update(updatePayload)
      .eq('id', productId);

    if (updateErr) {
      return NextResponse.json({ error: updateErr.message }, { status: 500 });
    }

    // Catat log perubahan HPP bila berubah
    if (body.costPrice !== undefined && Number(body.costPrice || 0) !== oldCost) {
      try {
        await supabaseAdmin.from('product_cost_logs').insert({
          product_id: productId,
          old_cost: oldCost,
          new_cost: Number(body.costPrice || 0),
          changed_by: auth.identity.email || auth.identity.userId,
          source: 'admin_rak_apk',
          created_at: new Date().toISOString(),
        });
      } catch {
        // Abaikan jika tabel log opsional memiliki skema berbeda
      }
    }

    return NextResponse.json({
      ok: true,
      productId,
      location: raw.Lokasi || '',
      expiredDate: raw.expiredDate || '',
    });
  } catch (err: any) {
    return NextResponse.json(
      { error: err?.message || 'Gagal memperbarui data produk' },
      { status: 500 }
    );
  }
}

