import { NextResponse } from 'next/server';
import { authenticatePosRequest } from '@/lib/pos-api-auth';
import { briDeriveExternalId, briSnapRequest } from '@/lib/briSnap';

const addMinutesJakartaIso = (minutes: number) => {
  const target = new Date(Date.now() + minutes * 60 * 1000);
  const j = new Date(target.getTime() + 7 * 60 * 60 * 1000);
  const pad2 = (n: number) => String(n).padStart(2, '0');
  return `${j.getUTCFullYear()}-${pad2(j.getUTCMonth() + 1)}-${pad2(j.getUTCDate())}T${pad2(j.getUTCHours())}:${pad2(j.getUTCMinutes())}:${pad2(j.getUTCSeconds())}+07:00`;
};

/**
 * POST /api/pos/qris
 * Generate QRIS MPM Dinamis untuk aplikasi kasir desktop (terautentikasi Bearer token).
 */
export async function POST(req: Request) {
  const auth = await authenticatePosRequest(req);
  if (!auth.ok) return auth.response;

  try {
    const body = await req.json();
    const referenceNo = String(body?.referenceNo || '').trim();
    const amount = Number(body?.amount);

    if (!referenceNo) {
      return NextResponse.json({ error: 'referenceNo wajib diisi' }, { status: 400 });
    }
    if (!Number.isFinite(amount) || amount <= 0) {
      return NextResponse.json({ error: 'amount harus > 0' }, { status: 400 });
    }

    const externalId = briDeriveExternalId(referenceNo);
    const expiresAt = addMinutesJakartaIso(15);
    const path = process.env.BRI_QRIS_GENERATE_PATH || '/snap/v1.0/qr/qr-mpm-generate';
    const callbackUrl =
      process.env.BRI_SNAP_CALLBACK_URL ||
      (process.env.NEXT_PUBLIC_APP_URL
        ? `${process.env.NEXT_PUBLIC_APP_URL}/api/webhooks/bri/qris`
        : '');

    const resp = await briSnapRequest({
      method: 'POST',
      path,
      body: {
        merchantId: process.env.BRI_SNAP_MERCHANT_ID,
        terminalId: process.env.BRI_SNAP_TERMINAL_ID,
        partnerReferenceNo: referenceNo,
        amount: { value: amount.toFixed(2), currency: 'IDR' },
        feeAmount: { value: '0.00', currency: 'IDR' },
        validityPeriod: expiresAt,
        additionalInfo: {
          ...(callbackUrl ? { callback: callbackUrl } : {}),
          ...(body?.description
            ? { productDetail: [{ name: String(body.description), quantity: 1, price: amount.toFixed(2) }] }
            : {}),
        },
      },
      externalId,
    });

    if (!resp.ok) {
      const msg = String((resp.data as any)?.responseMessage || (resp.data as any)?.error || 'Gagal generate QRIS');
      return NextResponse.json({ error: msg }, { status: 502 });
    }

    const d = resp.data as any;
    return NextResponse.json({
      ok: true,
      qrContent: String(d?.qrContent || d?.qrString || ''),
      referenceNo: String(d?.referenceNo || d?.qrReferenceNo || referenceNo),
      partnerReferenceNo: referenceNo,
      externalId,
      expiresAt,
    });
  } catch (err: any) {
    return NextResponse.json({ error: err?.message || 'Server error' }, { status: 500 });
  }
}

/**
 * GET /api/pos/qris?referenceNo=xxx
 * Cek status pembayaran QRIS MPM Dinamis untuk aplikasi kasir desktop.
 */
export async function GET(req: Request) {
  const auth = await authenticatePosRequest(req);
  if (!auth.ok) return auth.response;

  try {
    const { searchParams } = new URL(req.url);
    const referenceNo = (searchParams.get('referenceNo') || '').trim();
    if (!referenceNo) {
      return NextResponse.json({ error: 'referenceNo wajib diisi' }, { status: 400 });
    }

    const externalId = briDeriveExternalId(referenceNo);
    const path = process.env.BRI_QRIS_STATUS_PATH || '/snap/v1.0/qr/qr-mpm-query';
    const resp = await briSnapRequest({
      method: 'POST',
      path,
      body: {
        merchantId: process.env.BRI_SNAP_MERCHANT_ID,
        terminalId: process.env.BRI_SNAP_TERMINAL_ID,
        originalReferenceNo: referenceNo,
        serviceCode: '47',
      },
      externalId,
    });

    if (!resp.ok) {
      const msg = String((resp.data as any)?.responseMessage || (resp.data as any)?.error || 'Gagal cek status QRIS');
      return NextResponse.json({ error: msg }, { status: 502 });
    }

    const d = resp.data as any;
    const latestStatus = String(
      d?.latestTransactionStatus || d?.transactionStatus || d?.responseCode || ''
    ).toUpperCase();

    const paid =
      latestStatus === '00' ||
      latestStatus === 'SUCCESS' ||
      latestStatus === 'PAID' ||
      latestStatus === 'SETTLED' ||
      latestStatus.startsWith('200');

    return NextResponse.json({
      ok: true,
      paid,
      status: latestStatus || 'PENDING',
      referenceNo: String(d?.originalReferenceNo || d?.referenceNo || referenceNo),
    });
  } catch (err: any) {
    return NextResponse.json({ error: err?.message || 'Server error' }, { status: 500 });
  }
}

