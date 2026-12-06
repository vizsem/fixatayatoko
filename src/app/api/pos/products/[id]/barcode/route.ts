import { NextResponse } from 'next/server';
import { supabaseAdmin } from '@/lib/supabase';
import { authenticatePosRequest } from '@/lib/pos-api-auth';

export const dynamic = 'force-dynamic';

/**
 * PATCH /api/pos/products/[id]/barcode
 * Menautkan, mengubah, atau menghapus barcode utama maupun barcode per-satuan
 * dengan validasi anti-duplikat lintas produk.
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
    const cleanBarcode = String(body?.barcode || '').trim();
    const target: 'main' | 'unit' = body?.target === 'unit' ? 'unit' : 'main';
    const unitCode = String(body?.unitCode || '').trim();
    const allowClear = Boolean(body?.allowClear);

    if (!cleanBarcode && !allowClear) {
      return NextResponse.json({ error: 'Kode barcode wajib diisi' }, { status: 400 });
    }
    if (target === 'unit' && !unitCode) {
      return NextResponse.json({ error: 'Kode satuan (unitCode) wajib diisi' }, { status: 400 });
    }

    // Cek anti-duplikat jika barcode tidak kosong
    if (cleanBarcode) {
      const { data: dupRows } = await supabaseAdmin
        .from('products')
        .select('id, name, barcode, raw_data')
        .neq('id', productId)
        .or(
          `barcode.eq.${cleanBarcode},raw_data->>barcode.eq.${cleanBarcode},raw_data->>Barcode.eq.${cleanBarcode},raw_data.cs.{"units":[{"barcode":"${cleanBarcode}"}]},raw_data.cs.{"units":[{"Barcode":"${cleanBarcode}"}]}`
        )
        .limit(3);

      if (dupRows && dupRows.length > 0) {
        const conflict = dupRows[0] as any;
        return NextResponse.json(
          {
            error: `Barcode "${cleanBarcode}" sudah dipakai oleh produk "${conflict.name || conflict.id}"`,
            conflictProductId: conflict.id,
            conflictProductName: conflict.name,
          },
          { status: 409 }
        );
      }
    }

    const { data: prod, error: fetchErr } = await supabaseAdmin
      .from('products')
      .select('id, name, barcode, unit, raw_data')
      .eq('id', productId)
      .single();

    if (fetchErr || !prod) {
      return NextResponse.json({ error: 'Produk tidak ditemukan' }, { status: 404 });
    }

    const raw = (prod.raw_data && typeof prod.raw_data === 'object') ? { ...prod.raw_data } : {};
    let nextMainBarcode = prod.barcode;

    if (target === 'main') {
      nextMainBarcode = cleanBarcode || null;
      if (cleanBarcode) {
        raw.barcode = cleanBarcode;
        raw.Barcode = cleanBarcode;
      } else {
        delete raw.barcode;
        delete raw.Barcode;
      }
    } else {
      const units = Array.isArray(raw.units) ? [...raw.units] : [];
      const idx = units.findIndex(
        (u: any) => String(u?.code || u?.unit || '').trim().toLowerCase() === unitCode.toLowerCase()
      );
      if (idx >= 0) {
        units[idx] = { ...units[idx], barcode: cleanBarcode };
      } else {
        units.push({ code: unitCode, contains: 1, price: 0, barcode: cleanBarcode });
      }
      raw.units = units;
    }

    const { error: updateErr } = await supabaseAdmin
      .from('products')
      .update({
        barcode: nextMainBarcode,
        raw_data: raw,
        updated_at: new Date().toISOString(),
      })
      .eq('id', productId);

    if (updateErr) {
      return NextResponse.json({ error: updateErr.message }, { status: 500 });
    }

    return NextResponse.json({
      ok: true,
      productId,
      barcode: nextMainBarcode || '',
      units: Array.isArray(raw.units) ? raw.units : [],
    });
  } catch (err: any) {
    return NextResponse.json(
      { error: err?.message || 'Gagal memperbarui barcode produk' },
      { status: 500 }
    );
  }
}

