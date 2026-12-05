import { NextResponse } from 'next/server';
import { authenticatePosRequest } from '@/lib/pos-api-auth';
import { supabaseAdmin } from '@/lib/supabase';

/**
 * POST /api/pos/purchases/upload-proof
 * Menerima foto nota / surat jalan (base64) dari Android APK untuk dilampirkan ke PO.
 */
export async function POST(req: Request) {
  const auth = await authenticatePosRequest(req);
  if (!auth.ok) return auth.response;

  try {
    const body = await req.json();
    const poId = String(body?.poId || '').trim();
    const imageBase64 = String(body?.imageBase64 || '').trim();
    const fileName = String(body?.fileName || `nota-${Date.now()}.jpg`).replace(/[^a-zA-Z0-9._-]/g, '_');

    if (!poId || !imageBase64) {
      return NextResponse.json({ error: 'poId dan imageBase64 wajib diisi' }, { status: 400 });
    }

    const buffer = Buffer.from(imageBase64, 'base64');
    const storagePath = `po-proofs/${poId}/${Date.now()}-${fileName}`;
    let proofUrl = '';

    // Coba unggah ke Supabase Storage bucket 'uploads' / 'public', fallback ke data URL bila bucket belum dibuat
    for (const bucket of ['uploads', 'public', 'images']) {
      const { error: upErr } = await supabaseAdmin.storage
        .from(bucket)
        .upload(storagePath, buffer, { contentType: 'image/jpeg', upsert: true });
      if (!upErr) {
        const { data: pub } = supabaseAdmin.storage.from(bucket).getPublicUrl(storagePath);
        if (pub?.publicUrl) {
          proofUrl = pub.publicUrl;
          break;
        }
      }
    }

    if (!proofUrl) {
      proofUrl = `data:image/jpeg;base64,${imageBase64}`;
    }

    const { data: poRow, error: poErr } = await supabaseAdmin
      .from('purchases')
      .select('id, raw_data')
      .eq('id', poId)
      .maybeSingle();

    if (poErr || !poRow) {
      return NextResponse.json({ error: 'PO tidak ditemukan' }, { status: 404 });
    }

    const raw = (poRow.raw_data && typeof poRow.raw_data === 'object') ? { ...poRow.raw_data } : {};
    raw.invoiceProofUrl = proofUrl;
    raw.invoiceProofUploadedAt = new Date().toISOString();
    raw.invoiceProofUploadedBy = auth.identity.email || auth.identity.userId;

    await supabaseAdmin
      .from('purchases')
      .update({ raw_data: raw, updated_at: new Date().toISOString() })
      .eq('id', poId);

    return NextResponse.json({ ok: true, proofUrl });
  } catch (err: any) {
    return NextResponse.json(
      { error: err?.message || 'Gagal mengunggah foto nota PO' },
      { status: 500 }
    );
  }
}

