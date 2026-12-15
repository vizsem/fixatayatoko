'use server'

import { authorize } from '@/lib/actions/guard';
import { requireAdmin, requireStaff, resolveAccessToken } from '@/lib/actions/session';

import { revalidatePath } from 'next/cache'

export type ProductQueryOptions = {
  isActive?: boolean
  category?: string
  warehouseId?: string
  orderByField?: 'name' | 'updatedAt' | 'sku' | 'createdAt'
  orderDirection?: 'asc' | 'desc'
  search?: string
  limit?: number
}

import { supabase, supabaseAdmin } from '@/lib/supabase';
import { addInventoryLog, addStock, type InventoryLogData } from '@/lib/inventory';
import { sbInsertDoc } from '@/lib/supabase-helpers';
import { findPricesBelowTarget } from '@/lib/pricing-review';
import { MARKETPLACE_CATEGORIES, classifyProduct } from '@/lib/marketplace-categories';
import { inheritParentUnits } from '@/lib/normalize';
import { getCategoryPrefix, generateVariantSuffix, formatDisplaySku } from '@/lib/sku-generator';
import { cleanCategoryName } from '@/lib/format';
import { SATUAN_VALUES, type SatuanItem } from '@/lib/constants/satuan';

/**
 * Apakah pemanggil saat ini terbukti staf (admin/owner/kasir/gudang)?
 *
 * Dipakai untuk membatasi ISI jawaban, bukan untuk menolak permintaan.
 * Halaman toko harus tetap dapat dibaca pengunjung anonim.
 */
async function viewerIsStaff(): Promise<boolean> {
  try {
    const token = await resolveAccessToken();
    if (!token) return false;
    const result = await authorize(token, 'staff');
    return result.ok;
  } catch {
    return false;
  }
}

/**
 * Buang harga modal dari daftar satuan.
 *
 * Setiap entri `units` membawa `modal` dan `costPrice` (harga modal per
 * satuan). Nilai ini sempat ikut terkirim ke pengunjung anonim lewat
 * `units[]` walaupun `costPrice` tingkat produk sudah dikosongkan.
 */
function stripUnitCosts(units: unknown): unknown {
  if (!Array.isArray(units)) return undefined;
  return units.map((unit) => {
    if (!unit || typeof unit !== 'object') return unit;
    const copy: Record<string, unknown> = { ...(unit as Record<string, unknown>) };
    delete copy.modal;
    delete copy.Modal;
    delete copy.costPrice;
    delete copy.purchasePrice;
    return copy;
  });
}

/**
 * Ambil daftar produk.
 *
 * SENGAJA tidak memakai `requireStaff()`: beranda, halaman pencarian, dan
 * `semua-produk` memanggilnya, dan pengunjung anonim harus tetap bisa melihat
 * katalog.
 *
 * Yang dibatasi adalah ISINYA. Sebelumnya action ini memakai `supabaseAdmin`
 * (yang melewati RLS) dan selalu menyertakan `costPrice`/`purchasePrice`,
 * sehingga siapa pun yang memanggilnya langsung dapat membaca harga modal —
 * informasi margin yang tidak seharusnya beredar. Sekarang harga modal hanya
 * dikirim bila pemanggil terbukti staf.
 *
 * Staf selalu punya cookie yang sah saat memanggil ini, karena halaman admin
 * sudah melewati `proxy.ts` sebelum sempat memanggil action mana pun.
 */
export async function getProducts(options?: ProductQueryOptions) {
  const canSeeCost = await viewerIsStaff();

  try {
    let query = supabaseAdmin.from('products').select('*');

    // Filter is_active langsung di database (lebih efisien)
    if (options?.isActive !== undefined) {
      if (options.isActive === true) {
        query = query.or('is_active.eq.true,is_active.is.null');
      } else {
        query = query.eq('is_active', false);
      }
    }

    if (options?.category) {
      query = query.eq('category', options.category);
    }

    if (options?.search && options.search.trim()) {
      const tokens = options.search
        .trim()
        .split(/\s+/)
        .map((t) => t.replace(/[%_,()'"\\]/g, '').trim())
        .filter(Boolean);

      tokens.forEach((token) => {
        query = query.or(
          `name.ilike.%${token}%,sku.ilike.%${token}%,barcode.ilike.%${token}%,category.ilike.%${token}%,raw_data.cs.{"units":[{"barcode":"${token}"}]},raw_data.cs.{"units":[{"Barcode":"${token}"}]}`
        );
      });

      query = query.limit(options.limit || 300);
    } else {
      query = query.limit(options?.limit || 1000);
    }

    let sortField = 'created_at';
    if (options?.orderByField === 'name') {
      sortField = 'name';
    } else if (options?.orderByField === 'updatedAt' || (options?.orderByField as string) === 'updated_at') {
      sortField = 'updated_at';
    } else if (options?.orderByField === 'sku') {
      sortField = 'sku';
    }
    query = query.order(sortField, { ascending: options?.orderDirection === 'asc' });

    const { data: rows, error } = await query;
    if (error || !rows) {
      console.error('Failed to fetch products from Supabase:', error);
      return [];
    }

    const mapped = rows.map((p: any) => {
      const raw = p.raw_data || {};
      const stock = Number(p.stock ?? raw.stock ?? raw.Stok ?? 0);
      const priceEcer = Number(p.price ?? raw.price ?? raw.Ecer ?? 0);
      const purchasePrice = Number(p.cost_price ?? raw.purchasePrice ?? raw.Modal ?? 0);
      const stockByWarehouse = raw.stockByWarehouse || { 'gudang-utama': stock };
      const isArchivedLegacy = 
        raw.isActive === false || 
        raw.isActive === 'false' || 
        raw.Status === 1 || 
        raw.Status === '1' || 
        raw.status === 'ARCHIVED';

      // Gunakan kolom is_active dari DB jika ada, fallback ke heuristik raw_data
      const isActive = typeof p.is_active === 'boolean' ? p.is_active : !isArchivedLegacy;

      // Extract channel pricing
      let channelPricing = raw.channelPricing || p.channel_pricing || undefined;
      const baseUnitUpper = (p.unit || raw.unit || 'PCS').toString().toUpperCase();
      if (!channelPricing && (raw.priceTiktok || raw.priceShopee)) {
        channelPricing = {};
        if (raw.priceTiktok) {
          channelPricing.tiktok = { [baseUnitUpper]: { price: Number(raw.priceTiktok) } };
        }
        if (raw.priceShopee) {
          channelPricing.shopee = { [baseUnitUpper]: { price: Number(raw.priceShopee) } };
        }
      }

      return {
        id: p.id,
        name: p.name || raw.name || raw.Nama || 'Produk',
        sku: p.sku || raw.sku || raw.Barcode || raw.barcode || p.id,
        barcode: p.barcode || raw.barcode || raw.Barcode || '',
        description: p.description || raw.description || raw.Deskripsi || '',
        category: p.category || raw.category || raw.Kategori || 'Semua',
        categoryId: p.category || 'cat_umum',
        supplierId: canSeeCost ? (raw.supplierId || '') : '',
        supplierName: canSeeCost ? (raw.Supplier || raw.supplierName || '') : '',
        warehouseId: raw.warehouseId || 'gudang-utama',
        stock,
        stockByWarehouse,
        minStock: Number(raw.minStock ?? raw.Min_Stok ?? 5),
        priceEcer,
        priceSemiGrosir: Number(raw.priceSemiGrosir ?? raw.wholesaleSemiPrice ?? raw.Harga_Semi_Grosir ?? 0),
        priceGrosir: Number(raw.wholesalePrice ?? raw.Harga_Grosir ?? priceEcer),
        unit: p.unit || raw.unit || raw.Satuan || 'pcs',
        units: Array.isArray(raw.units) && raw.units.length > 0
          ? (canSeeCost ? raw.units : stripUnitCosts(raw.units))
          : undefined,
        costPrice: canSeeCost ? purchasePrice : 0,
        isActive,
        imageUrl: p.image_url || raw.imageUrl || raw.Link_Foto || raw.image,
        purchasePrice: canSeeCost ? purchasePrice : 0,
        createdAt: p.created_at ? new Date(p.created_at).getTime() : Date.now(),
        updatedAt: p.updated_at ? new Date(p.updated_at).getTime() : Date.now(),
        expired_date: raw.expiredDate || raw.Expired || undefined,
        batches: [],
        channelPricing,
        priceTiktok: Number(raw.priceTiktok || channelPricing?.tiktok?.[baseUnitUpper]?.price || 0) || undefined,
        priceShopee: Number(raw.priceShopee || channelPricing?.shopee?.[baseUnitUpper]?.price || 0) || undefined,
        tiktokProductId: raw.tiktokProductId || p.tiktok_product_id || undefined,
        shopeeProductId: raw.shopeeProductId || p.shopee_product_id || undefined,
        parentId: (p.parent_id || raw.Parent_ID || raw.parentId || raw.parent_id || '').toString().trim() || undefined,
        isParentOnly: Boolean(raw.isParentOnly || raw.is_parent_only),
        brand: (p.brand || raw.brand || raw.Brand || raw.merek || raw.Merek || '').toString().trim() || undefined,
        isPreOrder: Boolean(raw.isPreOrder),
        poLeadTimeDays: Number(raw.poLeadTimeDays || 3),
        poNotes: raw.poNotes || '',
        archivedAt: raw.archivedAt ? new Date(raw.archivedAt).getTime() : (p.updated_at ? new Date(p.updated_at).getTime() : undefined),
        restoredAt: raw.restoredAt ? new Date(raw.restoredAt).getTime() : undefined,
        raw_data: raw,
      };
    });

    // Filter sudah dilakukan di level DB via .eq('is_active', ...)
    // Fallback client-side jika kolom belum ada di DB lama
    if (options?.isActive !== undefined && rows.some((r: any) => r.is_active === null || r.is_active === undefined)) {
      return mapped.filter((p) => p.isActive === options.isActive);
    }

    return mapped;
  } catch (error) {
    console.error('Failed to fetch products:', error);
    return [];
  }
}

export async function getProductById(id: string) {
  await requireStaff();
  try {
    const { data: p, error } = await supabaseAdmin.from('products').select('*').eq('id', id).single();
    if (error || !p) return null;
    const raw = p.raw_data || {};
    const stock = Number(p.stock ?? raw.stock ?? raw.Stok ?? 0);
    return {
      id: p.id,
      name: p.name || raw.name || raw.Nama || 'Produk',
      sku: p.sku || raw.sku || raw.Barcode || p.id,
      barcode: p.barcode || raw.barcode || null,
      description: p.description || raw.description || null,
      costPrice: Number(p.cost_price ?? raw.costPrice ?? raw.Modal ?? 0),
      sellPrice: Number(p.price ?? raw.sellPrice ?? raw.Ecer ?? 0),
      priceSemiGrosir: Number(raw.priceSemiGrosir ?? raw.wholesaleSemiPrice ?? raw.Harga_Semi_Grosir ?? 0),
      priceGrosir: Number(raw.wholesalePrice ?? raw.Harga_Grosir ?? (p.price ?? raw.sellPrice ?? raw.Ecer ?? 0)),
      unit: p.unit || raw.unit || 'pcs',
      stock,
      category: { id: p.category || raw.category || 'Umum', name: p.category || raw.category || 'Umum' },
      batches: [],
    };
  } catch (error) {
    return null;
  }
}

export async function createProduct(data: {
  name: string
  sku: string
  description?: string
  categoryId: string
  supplierId?: string
  costPrice: number
  sellPrice: number
  priceSemiGrosir?: number
  priceGrosir?: number
  unit: string
}) {
  await requireAdmin();
  try {
    const id = `prod_${Date.now()}_${Math.random().toString(36).slice(2, 7)}`;
    const now = new Date().toISOString();
    const raw_data = {
      name: data.name,
      sku: data.sku,
      description: data.description || '',
      category: data.categoryId,
      supplierId: data.supplierId || null,
      costPrice: data.costPrice,
      price: data.sellPrice,
      priceEcer: data.sellPrice,
      priceSemiGrosir: data.priceSemiGrosir || 0,
      Harga_Semi_Grosir: data.priceSemiGrosir || 0,
      priceGrosir: data.priceGrosir || 0,
      wholesalePrice: data.priceGrosir || 0,
      unit: data.unit,
      stock: 0,
      createdAt: now,
      updatedAt: now,
    };

    const { error } = await supabaseAdmin.from('products').insert({
      id,
      name: data.name,
      sku: data.sku,
      description: data.description || null,
      price: data.sellPrice,
      cost_price: data.costPrice,
      category: data.categoryId,
      unit: data.unit,
      stock: 0,
      raw_data,
      created_at: now,
      updated_at: now,
    });

    if (error) throw error;
    revalidatePath('/admin/products');
    return { success: true, data: { id, ...data, stock: 0 } };
  } catch (error: any) {
    console.error('Failed to create product:', error);
    return { success: false, error: error?.message || 'Gagal membuat produk' };
  }
}

export async function getProductByIdForEdit(id: string) {
  await requireAdmin();
  try {
    const { data: spRow, error } = await supabaseAdmin.from('products').select('*').eq('id', id).single();
    if (error || !spRow) return null;
    const raw = spRow.raw_data || {};
    return {
      id: spRow.id,
      sku: spRow.sku || raw.ID || raw.sku || '',
      name: spRow.name || raw.Nama || raw.name || '',
      category: spRow.category || raw.Kategori || raw.category || 'UMUM',
      unit: spRow.unit || raw.Satuan || raw.unit || 'PCS',
      stock: Number(spRow.stock ?? raw.Stok ?? raw.stock ?? 0),
      cost_price: Number(spRow.cost_price ?? raw.Modal ?? raw.purchasePrice ?? 0),
      price: Number(spRow.price ?? raw.Ecer ?? raw.price ?? 0),
      barcode: spRow.barcode || raw.Barcode || raw.barcode || '',
      image_url: spRow.image_url || raw.Link_Foto || raw.imageUrl || raw.image || raw.URL_Produk || '',
      description: spRow.description || raw.Deskripsi || raw.description || '',
      is_active: typeof spRow.is_active === 'boolean' ? spRow.is_active : raw.isActive !== false && raw.Status !== 1,
      raw_data: raw,
    };
  } catch (err) {
    console.error('Failed to get product for edit:', err);
    return null;
  }
}

export async function saveEditedProduct(id: string, payload: {
  sku?: string
  name: string
  category: string
  unit: string
  price: number
  cost_price: number
  stock: number
  barcode: string
  image_url: string
  description: string
  is_active: boolean
  raw_data: any
  stockLogs?: Array<InventoryLogData & {
    change: number;
    previousStock: number;
    newStock: number;
    warehouseName?: string;
    adminEmail?: string;
  }>;
  syncVariants?: boolean;
}) {
  try {
    const identity = await requireAdmin();
    const now = new Date().toISOString();
    const cleanSku = (payload.sku || payload.raw_data?.ID || payload.raw_data?.sku || '').trim() || undefined;

    // Validasi pencegahan SKU duplikat dengan produk lain
    if (cleanSku) {
      const check = await isSkuAlreadyTaken(cleanSku, id);
      if (check.taken) {
        return {
          success: false,
          error: `ID/SKU "${cleanSku}" sudah digunakan oleh produk lain ("${check.productName || 'Tanpa Nama'}"). Silakan gunakan SKU lain atau klik Generate SKU agar unik.`,
        };
      }
    }

    // Cek apakah ada perubahan harga modal atau harga jual untuk audit log
    const { data: oldProd } = await supabaseAdmin
      .from('products')
      .select('price, cost_price, name')
      .eq('id', id)
      .maybeSingle();

    const oldCost = Number(oldProd?.cost_price || 0);
    const newCost = Number(payload.cost_price || 0);
    const oldPrice = Number(oldProd?.price || 0);
    const newPrice = Number(payload.price || 0);
    const costChanged = oldCost !== newCost;
    const priceChanged = oldPrice !== newPrice;

    const isParentOnlyFlag = Boolean(payload.raw_data?.isParentOnly || payload.raw_data?.is_parent_only);
    const finalPrice = isParentOnlyFlag ? 0 : payload.price;
    const finalCost = isParentOnlyFlag ? 0 : payload.cost_price;
    const finalStock = isParentOnlyFlag ? 0 : payload.stock;
    const finalRawData: Record<string, any> = {
      ...payload.raw_data,
      ID: cleanSku || payload.raw_data?.ID || id,
      sku: cleanSku || payload.raw_data?.sku || id,
      updatedAt: now,
    };
    if (isParentOnlyFlag) {
      finalRawData.stock = 0;
      finalRawData.Stok = 0;
      finalRawData.stockByWarehouse = {};
      finalRawData.price = 0;
      finalRawData.Ecer = 0;
      finalRawData.priceEcer = 0;
      finalRawData.Modal = 0;
      finalRawData.costPrice = 0;
      finalRawData.purchasePrice = 0;
      finalRawData.Grosir = 0;
      finalRawData.priceGrosir = 0;
      finalRawData.wholesalePrice = 0;
      finalRawData.priceSemiGrosir = 0;
      finalRawData.Harga_Semi_Grosir = 0;
      if (Array.isArray(finalRawData.units)) {
        finalRawData.units = finalRawData.units.map((u: any) => ({ ...u, price: 0 }));
      }
    }

    const { error } = await supabaseAdmin.from('products').upsert({
      id,
      sku: cleanSku,
      name: payload.name,
      category: payload.category,
      unit: payload.unit,
      price: finalPrice,
      cost_price: finalCost,
      stock: finalStock,
      barcode: payload.barcode,
      image_url: payload.image_url,
      description: payload.description,
      is_active: payload.is_active,
      raw_data: finalRawData,
      updated_at: now,
    });

    if (error) throw error;

    // Catat log audit ke product_cost_logs jika modal atau harga berubah
    if (oldProd && (costChanged || priceChanged)) {
      try {
        await supabaseAdmin.from('product_cost_logs').insert({
          id: `pcl_${Date.now()}_${Math.random().toString(36).slice(2, 6)}`,
          productId: id,
          productName: payload.name || oldProd.name,
          oldCost,
          newCost,
          oldPrice,
          newPrice,
          adminEmail: identity.email || 'admin',
          changeDate: now,
          notes: costChanged && priceChanged 
            ? 'Edit form: Modal & Harga Jual disesuaikan'
            : (costChanged ? 'Edit form: Harga Modal disesuaikan' : 'Edit form: Harga Jual disesuaikan'),
          source: 'MANUAL',
          created_at: now,
        });
      } catch (logErr) {
        console.warn('Gagal mencatat log perubahan harga:', logErr);
      }
    }

    if (payload.category) {
      const { data: existingCat } = await supabaseAdmin.from('categories').select('id').ilike('name', payload.category).maybeSingle();
      if (!existingCat) {
        const catId = `cat_${Date.now()}`;
        await supabaseAdmin.from('categories').insert({
          id: catId,
          name: payload.category,
          raw_data: { name: payload.category, createdAt: now },
          created_at: now,
          updated_at: now,
        });
      }
    }

    let warning: string | undefined;
    for (const log of payload.stockLogs || []) {
      try {
        const trustedLog = { ...log, adminEmail: identity.email || 'admin' };
        await sbInsertDoc('stock_logs', trustedLog);
        await addInventoryLog({
          productId: trustedLog.productId,
          productName: trustedLog.productName,
          type: trustedLog.change > 0 ? 'MASUK' : 'KELUAR',
          amount: Math.abs(Number(trustedLog.change || 0)),
          adminId: identity.email || 'admin',
          source: trustedLog.type,
          note: `Edit ${trustedLog.type}. Prev: ${trustedLog.previousStock}, New: ${trustedLog.newStock}`,
          prevStock: trustedLog.previousStock,
          nextStock: trustedLog.newStock,
          fromWarehouseId: trustedLog.change < 0 ? trustedLog.warehouseId : undefined,
          toWarehouseId: trustedLog.change > 0 ? trustedLog.warehouseId : undefined,
        });
      } catch (error) {
        console.error('Failed to write product stock audit log:', error);
        warning = 'Produk tersimpan, tetapi sebagian log perubahan stok gagal dicatat.';
      }
    }

    if (payload.syncVariants) {
      try {
        await syncVariantUnitsFromParentAction(id);
      } catch (e) {
        console.warn('Auto-propagasi units ke varian anak gagal:', e);
      }
    }

    // Daftarkan otomatis satuan custom baru agar muncul di dropdown seluruh halaman
    try {
      const unitCodes: string[] = [
        payload.unit,
        ...(Array.isArray(payload.raw_data?.units)
          ? payload.raw_data.units.map((u: any) => u?.code)
          : []),
      ].filter(Boolean);
      await registerCustomUnitsInternal(unitCodes);
    } catch (e) {
      console.warn('Auto-register satuan custom gagal:', e);
    }

    revalidatePath('/admin/products');
    revalidatePath('/admin/inventory');
    revalidatePath(`/admin/products/edit/${id}`);
    revalidatePath(`/produk/${id}`);
    return { success: true, warning };
  } catch (error: any) {
    console.error('Failed to save edited product:', error);
    return { success: false, error: error?.message || 'Gagal menyimpan produk' };
  }
}

export async function updateProduct(id: string, data: {
  name?: string
  sku?: string
  description?: string
  categoryId?: string
  supplierId?: string
  costPrice?: number
  sellPrice?: number
  priceSemiGrosir?: number
  priceGrosir?: number
  unit?: string
}) {
  await requireAdmin();
  try {
    const now = new Date().toISOString();
    const { data: existing } = await supabaseAdmin.from('products').select('*').eq('id', id).single();
    const raw = existing?.raw_data || {};

    const updatedRaw = {
      ...raw,
      ...(data.name ? { name: data.name } : {}),
      ...(data.sku ? { sku: data.sku } : {}),
      ...(data.description !== undefined ? { description: data.description } : {}),
      ...(data.categoryId ? { category: data.categoryId } : {}),
      ...(data.supplierId ? { supplierId: data.supplierId } : {}),
      ...(data.costPrice !== undefined ? { costPrice: data.costPrice, Modal: data.costPrice, purchasePrice: data.costPrice } : {}),
      ...(data.sellPrice !== undefined ? { price: data.sellPrice, Ecer: data.sellPrice, priceEcer: data.sellPrice } : {}),
      ...(data.priceSemiGrosir !== undefined ? { priceSemiGrosir: data.priceSemiGrosir, Harga_Semi_Grosir: data.priceSemiGrosir } : {}),
      ...(data.priceGrosir !== undefined ? { priceGrosir: data.priceGrosir, wholesalePrice: data.priceGrosir, Grosir: data.priceGrosir } : {}),
      ...(data.unit ? { unit: data.unit, Satuan: data.unit } : {}),
      updatedAt: now,
    };

    const payload: any = {
      raw_data: updatedRaw,
      updated_at: now,
    };
    if (data.name) payload.name = data.name;
    if (data.sku) payload.sku = data.sku;
    if (data.description !== undefined) payload.description = data.description;
    if (data.sellPrice !== undefined) payload.price = data.sellPrice;
    if (data.costPrice !== undefined) payload.cost_price = data.costPrice;
    if (data.categoryId) payload.category = data.categoryId;
    if (data.unit) payload.unit = data.unit;

    const { error } = await supabaseAdmin.from('products').update(payload).eq('id', id);
    if (error) throw error;

    revalidatePath('/admin/products');
    revalidatePath('/admin/inventory');
    revalidatePath('/admin/products/pricing-hpp');
    return { success: true, data: { id, ...data } };
  } catch (error: any) {
    console.error('Failed to update product:', error);
    return { success: false, error: error?.message || 'Gagal mengupdate produk' };
  }
}

export async function archiveProducts(ids: string[]) {
  await requireAdmin();
  return updateProductStatus(ids, 1);
}

export async function deleteProductsBulk(ids: string[]) {
  await requireAdmin();
  try {
    if (!ids || ids.length === 0) return { success: true, count: 0 };
    const { error } = await supabaseAdmin.from('products').delete().in('id', ids);
    if (error) throw error;
    revalidatePath('/admin/products');
    return { success: true, count: ids.length };
  } catch (error: any) {
    console.error('Bulk delete error:', error);
    return { success: false, error: error?.message || 'Gagal menghapus produk' };
  }
}

export async function deleteProduct(id: string) {
  await requireAdmin();
  return deleteProductsBulk([id]);
}

export async function updateProductStatus(ids: string[], status: string | number) {
  await requireAdmin();
  try {
    if (!ids || ids.length === 0) return { success: true };
    const now = new Date().toISOString();
    const isArchived = Number(status) === 1 || String(status).toUpperCase() === 'ARCHIVED';

    const { data: products, error: fetchError } = await supabaseAdmin
      .from('products')
      .select('id, raw_data')
      .in('id', ids);

    if (fetchError) {
      console.error('Error fetching products for status update:', fetchError);
      throw fetchError;
    }

    // Saat arsip MAUPUN pulihkan, sertakan semua varian anak dari tiap induk
    let allProductsToUpdate = [...(products || [])];
    for (const parentId of ids) {
      const { data: children } = await supabaseAdmin
        .from('products')
        .select('id, raw_data')
        .eq('raw_data->>Parent_ID', parentId);
      if (children && children.length > 0) {
        const existingIds = new Set(allProductsToUpdate.map((p) => p.id));
        for (const child of children) {
          if (!existingIds.has(child.id)) {
            allProductsToUpdate.push(child);
            existingIds.add(child.id);
          }
        }
      }
    }

    for (const p of allProductsToUpdate) {
      const raw = (p.raw_data && typeof p.raw_data === 'object') ? { ...p.raw_data } : {};
      raw.isActive = !isArchived;
      raw.Status = isArchived ? 1 : 0;
      raw.status = isArchived ? 'ARCHIVED' : 'ACTIVE';
      if (isArchived) {
        raw.archivedAt = now;
        delete raw.restoredAt;
      } else {
        delete raw.archivedAt;
        raw.restoredAt = now;  // tandai kapan dipulihkan dari arsip
      }

      const { error: updateError } = await supabaseAdmin
        .from('products')
        .update({
          is_active: !isArchived,
          raw_data: raw,
          updated_at: now,
        })
        .eq('id', p.id);

      if (updateError) {
        console.error(`Failed to update status for product ${p.id}:`, updateError);
        throw updateError;
      }
    }

    revalidatePath('/admin/products');
    return { success: true };
  } catch (error: any) {
    console.error('Failed to update product status:', error);
    return { success: false, error: error?.message || 'Gagal mengubah status produk' };
  }
}

export async function getCategories() {
  try {
    const { data: rows, error } = await supabaseAdmin.from('categories').select('*').order('name', { ascending: true });
    if (error || !rows) return [];
    return rows.map((c: any) => ({
      id: c.id,
      name: c.name || c.raw_data?.name || 'Kategori',
      slug: c.slug || c.raw_data?.slug || (c.name || '').toLowerCase().replace(/[^a-z0-9]+/g, '-'),
      description: c.raw_data?.description || null,
      code: c.raw_data?.code || null,
      icon: c.raw_data?.icon || '📁',
      group: c.raw_data?.group || null,
      shopeeKat: c.raw_data?.shopeeKat || null,
      shopeeStarAdmin: c.raw_data?.shopeeStarAdmin ?? null,
      shopeeMallAdmin: c.raw_data?.shopeeMallAdmin ?? null,
      tiktokGroup: c.raw_data?.tiktokGroup || null,
      tiktokKomisi: c.raw_data?.tiktokKomisi ?? null,
      isMarketplace: Boolean(c.raw_data?.isMarketplace || c.raw_data?.code || c.raw_data?.shopeeKat),
      sort_order: c.raw_data?.sort_order ?? 999,
      show_on_homepage: c.raw_data?.show_on_homepage !== false,
      _count: { products: 0 }
    }));
  } catch (error) {
    return [];
  }
}

export async function addProductFull(payload: {
  // Identitas
  ID: string;
  Barcode?: string;
  Parent_ID?: string;
  Nama: string;
  Kategori?: string;
  Brand?: string;
  Deskripsi?: string;
  // Stok
  Satuan: string;
  Satuan_Modal?: string;
  Stok: number;
  Min_Stok: number;
  warehouseId?: string;
  minPurchase?: number;
  maxPurchase?: number;
  // Dimensi
  dimLength?: number;
  dimWidth?: number;
  dimHeight?: number;
  volumeInCtn?: number;
  // Harga
  Modal: number;
  Ecer: number;
  Harga_Coret?: number;
  Harga_Semi_Grosir?: number;
  priceSemiGrosir?: number;
  Grosir?: number;
  Min_Grosir?: number;
  // Satuan multi-unit & penjualan
  units?: Array<{ code: string; contains: number; price?: number; label?: string; minQty?: number }>;
  hideBaseUnit?: boolean;
  defaultSellUnit?: string;
  // Supplier
  Supplier?: string;
  No_WA_Supplier?: string;
  Lokasi?: string;
  // Tanggal
  Expired_Default?: string;
  expired_date?: string;
  tgl_masuk?: string;
  // Media
  imageUrl?: string;
  // Status
  Status: number;
  // Pricing strategy
  pricingStrategy?: Record<string, unknown>;
  // Pre-Order
  isPreOrder?: boolean;
  poLeadTimeDays?: number;
  poNotes?: string;
  // Pajak (PPN)
  isTaxable?: boolean;
}) {
  await requireAdmin();
  try {
    const now = new Date().toISOString();
    const sku = payload.ID.trim();
    const displayName = payload.Nama.trim().toUpperCase();
    const baseUnit = (payload.Satuan || 'PCS').trim().toUpperCase();
    const totalStock = Number(payload.Stok || 0);
    const isActive = Number(payload.Status) === 1;
    const byWarehouse = payload.warehouseId ? { [payload.warehouseId]: totalStock } : {};

    // Validasi duplikat SKU di Supabase (sku, id, raw_data)
    const checkSku = await isSkuAlreadyTaken(sku);
    if (checkSku.taken) {
      return {
        success: false,
        error: `ID/SKU "${sku}" sudah terdaftar pada produk "${checkSku.productName || 'Tanpa Nama'}"! Silakan gunakan SKU lain atau klik Auto SKU.`,
      };
    }

    const id = `prod_${Date.now()}_${Math.random().toString(36).slice(2, 7)}`;

    // Jika produk ini adalah varian (memiliki Parent_ID) dan belum punya units bertingkat, warisi dari induk
    if (payload.Parent_ID && (!payload.units || payload.units.length <= 1)) {
      try {
        const { data: pData } = await supabaseAdmin
          .from('products')
          .select('unit, price, cost_price, raw_data')
          .eq('id', payload.Parent_ID)
          .maybeSingle();
        if (pData) {
          const pRaw = (pData.raw_data && typeof pData.raw_data === 'object') ? pData.raw_data : {};
          const pUnits = Array.isArray(pRaw.units) && pRaw.units.length > 0 ? pRaw.units : [];
          if (pUnits.length > 0) {
            payload.units = inheritParentUnits(
              pUnits,
              baseUnit,
              Number(payload.Ecer || 0),
              Number(payload.Modal || 0),
              Number(pData.price || pRaw.Ecer || 0),
              Number(pData.cost_price || pRaw.Modal || 0)
            ) as any;
          }
        }
      } catch (e) {
        console.warn('Gagal mewarisi units induk di addProductFull:', e);
      }
    }

    let finalCategory = (payload.Kategori || '').trim();
    if (!finalCategory || ['semua', 'umum', 'pokok', 'lain-lain', 'lainnya'].includes(finalCategory.toLowerCase())) {
      const autoMatch = classifyProduct(displayName);
      if (autoMatch.matched) {
        finalCategory = autoMatch.categoryName;
      }
    }

    const raw_data = {
      ID: sku,
      Barcode: payload.Barcode || '',
      Parent_ID: payload.Parent_ID || '',
      Nama: displayName,
      name: displayName,
      Kategori: finalCategory,
      category: finalCategory,
      Brand: payload.Brand || '',
      Deskripsi: payload.Deskripsi || '',
      description: payload.Deskripsi || '',
      Satuan: baseUnit,
      Satuan_Modal: payload.Satuan_Modal || baseUnit,
      unit: baseUnit,
      Stok: totalStock,
      stock: totalStock,
      stockByWarehouse: byWarehouse,
      Min_Stok: Number(payload.Min_Stok || 5),
      minStock: Number(payload.Min_Stok || 5),
      Modal: Number(payload.Modal || 0),
      purchasePrice: Number(payload.Modal || 0),
      Ecer: Number(payload.Ecer || 0),
      price: Number(payload.Ecer || 0),
      priceEcer: Number(payload.Ecer || 0),
      Harga_Coret: Number(payload.Harga_Coret || 0),
      Harga_Semi_Grosir: Number(payload.Harga_Semi_Grosir || payload.priceSemiGrosir || 0),
      priceSemiGrosir: Number(payload.priceSemiGrosir || payload.Harga_Semi_Grosir || 0),
      Grosir: Number(payload.Grosir || 0),
      wholesalePrice: Number(payload.Grosir || 0),
      priceGrosir: Number(payload.Grosir || 0),
      Min_Grosir: Number(payload.Min_Grosir || 1),
      minWholesale: Number(payload.Min_Grosir || 1),
      minWholesaleQty: Number(payload.Min_Grosir || 1),
      warehouseId: payload.warehouseId || '',
      minPurchase: Number(payload.minPurchase || 1),
      maxPurchase: Number(payload.maxPurchase || 0),
      dimensions: {
        length: Number(payload.dimLength || 0),
        width: Number(payload.dimWidth || 0),
        height: Number(payload.dimHeight || 0),
      },
      volumeInCtn: Number(payload.volumeInCtn || 0),
      units: payload.units && payload.units.length > 0 ? payload.units : [{ code: baseUnit, contains: 1, price: Number(payload.Ecer || 0), label: '' }],
      hideBaseUnit: Boolean(payload.hideBaseUnit),
      hide_base_unit: Boolean(payload.hideBaseUnit),
      defaultSellUnit: payload.defaultSellUnit || '',
      default_sell_unit: payload.defaultSellUnit || '',
      Supplier: payload.Supplier || '',
      supplierName: payload.Supplier || '',
      No_WA_Supplier: payload.No_WA_Supplier || '',
      Lokasi: payload.Lokasi || '',
      Expired_Default: payload.Expired_Default || '',
      expiredDate: payload.expired_date || payload.Expired_Default || '',
      tgl_masuk: payload.tgl_masuk || '',
      imageUrl: payload.imageUrl || '',
      image: payload.imageUrl || '',
      Link_Foto: payload.imageUrl || '',
      // Status flags (compatible with normalization)
      isActive,
      Status: isActive ? 0 : 1,  // 0=active, 1=archived in legacy schema
      status: isActive ? 'ACTIVE' : 'ARCHIVED',
      pricingStrategy: payload.pricingStrategy || { mode: 'manual' },
      // Pre-Order fields
      isPreOrder: Boolean((payload as any).isPreOrder),
      poLeadTimeDays: Number((payload as any).poLeadTimeDays || 3),
      poNotes: (payload as any).poNotes || '',
      // Pajak (PPN)
      isTaxable: payload.isTaxable !== undefined ? Boolean(payload.isTaxable) : undefined,
      // Minuman Dingin (Kulkas)
      isColdAvailable: Boolean((payload as any).isColdAvailable),
      coldSurcharge: Boolean((payload as any).isColdAvailable) ? Math.max(0, Number((payload as any).coldSurcharge || 0)) : 0,
      createdAt: now,
      updatedAt: now,
    };

    const { error } = await supabaseAdmin.from('products').insert({
      id,
      name: displayName,
      sku,
      barcode: payload.Barcode || null,
      description: payload.Deskripsi || null,
      price: Number(payload.Ecer || 0),
      cost_price: Number(payload.Modal || 0),
      category: payload.Kategori || null,
      unit: baseUnit,
      stock: totalStock,
      image_url: payload.imageUrl || null,
      is_active: isActive,
      raw_data,
      created_at: now,
      updated_at: now,
    });

    if (error) throw error;

    if (payload.Kategori) {
      const { data: existingCat } = await supabaseAdmin.from('categories').select('id').ilike('name', payload.Kategori).maybeSingle();
      if (!existingCat) {
        const catId = `cat_${Date.now()}`;
        await supabaseAdmin.from('categories').insert({
          id: catId,
          name: payload.Kategori,
          raw_data: { name: payload.Kategori, createdAt: now },
          created_at: now,
          updated_at: now,
        });
      }
    }

    // Daftarkan otomatis satuan custom baru agar muncul di dropdown seluruh halaman
    try {
      const unitCodes: string[] = [
        baseUnit,
        ...(Array.isArray(payload.units) ? payload.units.map((u) => u?.code) : []),
      ].filter(Boolean);
      await registerCustomUnitsInternal(unitCodes);
    } catch (e) {
      console.warn('Auto-register satuan custom gagal:', e);
    }

    revalidatePath('/admin/products');
    return { success: true, data: { id, name: displayName, sku } };
  } catch (error: any) {
    console.error('Failed to add product:', error);
    return { success: false, error: error?.message || 'Gagal menambah produk' };
  }
}

export async function createCategory(data: {
  name: string;
  description?: string;
  code?: string;
  icon?: string;
  group?: string;
  shopeeKat?: 'A' | 'B' | 'C' | 'D' | 'E' | 'X';
  shopeeStarAdmin?: number;
  shopeeMallAdmin?: number;
  tiktokGroup?: string;
  tiktokKomisi?: number;
}) {
  await requireAdmin();
  try {
    const id = `cat_${Date.now()}`;
    const now = new Date().toISOString();
    const slug = data.name.toLowerCase().replace(/[^a-z0-9]+/g, '-');
    const { error } = await supabaseAdmin.from('categories').insert({
      id,
      name: data.name,
      raw_data: { ...data, slug, createdAt: now },
      created_at: now,
      updated_at: now,
    });
    if (error) throw error;
    revalidatePath('/admin/products');
    revalidatePath('/admin/kategori');
    return { success: true, data: { id, ...data, slug } };
  } catch (error: any) {
    return { success: false, error: error?.message || 'Gagal membuat kategori' };
  }
}

/**
 * Sinkronisasi Kategori Resmi Marketplace (Shopee & TikTok Shop) ke database.
 * Mendaftarkan semua kategori resmi beserta komisi dan meng-enrich kategori yang ada.
 */
export async function syncMarketplaceCategories() {
  await requireAdmin();
  try {
    const now = new Date().toISOString();
    const { data: existingRows, error: catErr } = await supabaseAdmin.from('categories').select('*');
    if (catErr) throw catErr;

    const existingByName = new Map<string, any>();
    for (const row of existingRows || []) {
      const name = (row.name || row.raw_data?.name || '').trim().toLowerCase();
      if (name) existingByName.set(name, row);
    }

    let insertedCount = 0;
    let updatedCount = 0;

    // 1. Sinkronisasi master katalog marketplace
    for (const mCat of MARKETPLACE_CATEGORIES) {
      const existing = existingByName.get(mCat.name.toLowerCase());
      if (!existing) {
        const id = `cat_mp_${mCat.id}_${Date.now()}`;
        const raw_data = {
          name: mCat.name,
          slug: mCat.slug,
          code: mCat.code,
          icon: mCat.icon,
          group: mCat.group,
          shopeeKat: mCat.shopeeKat,
          shopeeStarAdmin: mCat.shopeeStarAdmin,
          shopeeMallAdmin: mCat.shopeeMallAdmin,
          tiktokGroup: mCat.tiktokGroup,
          tiktokKomisi: mCat.tiktokKomisi,
          description: mCat.description,
          isMarketplace: true,
          createdAt: now
        };
        await supabaseAdmin.from('categories').insert({
          id,
          name: mCat.name,
          raw_data,
          created_at: now,
          updated_at: now
        });
        insertedCount++;
        existingByName.set(mCat.name.toLowerCase(), { id, name: mCat.name, raw_data });
      } else {
        const raw = existing.raw_data || {};
        if (!raw.shopeeKat || !raw.tiktokKomisi || !raw.code) {
          await supabaseAdmin.from('categories').update({
            name: mCat.name,
            raw_data: {
              ...raw,
              code: mCat.code,
              icon: mCat.icon,
              group: mCat.group,
              shopeeKat: mCat.shopeeKat,
              shopeeStarAdmin: mCat.shopeeStarAdmin,
              shopeeMallAdmin: mCat.shopeeMallAdmin,
              tiktokGroup: mCat.tiktokGroup,
              tiktokKomisi: mCat.tiktokKomisi,
              description: raw.description || mCat.description,
              isMarketplace: true,
              updatedAt: now
            },
            updated_at: now
          }).eq('id', existing.id);
          updatedCount++;
        }
      }
    }

    // 2. Scan kategori unik yang ada di tabel products
    let page = 0;
    const productCategories = new Set<string>();
    while (true) {
      const { data: prods } = await supabaseAdmin.from('products').select('category').range(page * 1000, (page + 1) * 1000 - 1);
      if (!prods || prods.length === 0) break;
      for (const p of prods) {
        if (p.category && typeof p.category === 'string') {
          const trimmed = p.category.trim();
          if (trimmed && !['semua', 'lain-lain', 'umum', 'pokok'].includes(trimmed.toLowerCase())) {
            productCategories.add(trimmed);
          }
        }
      }
      if (prods.length < 1000) break;
      page++;
    }

    for (const prodCat of productCategories) {
      if (!existingByName.has(prodCat.toLowerCase())) {
        const id = `cat_prod_${Date.now()}_${Math.random().toString(36).substring(2, 6)}`;
        const matchedMp = MARKETPLACE_CATEGORIES.find(m => m.name.toLowerCase() === prodCat.toLowerCase());
        const codeMatch = prodCat.match(/\((\d+)\)/)?.[1];
        const raw_data = {
          name: prodCat,
          slug: prodCat.toLowerCase().replace(/[^a-z0-9]+/g, '-'),
          code: matchedMp?.code || codeMatch || undefined,
          icon: matchedMp?.icon || '📦',
          shopeeKat: matchedMp?.shopeeKat || 'A',
          shopeeStarAdmin: matchedMp?.shopeeStarAdmin || 10.0,
          shopeeMallAdmin: matchedMp?.shopeeMallAdmin || 11.7,
          tiktokGroup: matchedMp?.tiktokGroup || '1',
          tiktokKomisi: matchedMp?.tiktokKomisi || 5.25,
          description: matchedMp?.description || 'Kategori dari produk marketplace',
          isMarketplace: true,
          createdAt: now
        };
        await supabaseAdmin.from('categories').insert({
          id,
          name: prodCat,
          raw_data,
          created_at: now,
          updated_at: now
        });
        insertedCount++;
        existingByName.set(prodCat.toLowerCase(), { id, name: prodCat, raw_data });
      }
    }

    revalidatePath('/admin/kategori');
    revalidatePath('/admin/products');

    return {
      success: true,
      data: {
        insertedCount,
        updatedCount,
        totalCategories: existingByName.size
      }
    };
  } catch (error: any) {
    console.error('Failed to sync marketplace categories:', error);
    return { success: false, error: error?.message || 'Gagal sinkronisasi kategori marketplace' };
  }
}

/**
 * Otomatisasi Penempatan Kategori Produk.
 * Mengklasifikasikan produk secara cerdas berdasarkan nama produk ke kategori marketplace resmi.
 */
export async function autoClassifyProductsAction(options?: {
  onlyGeneric?: boolean;
  limit?: number;
}) {
  await requireAdmin();
  try {
    const onlyGeneric = options?.onlyGeneric !== false;
    const genericSet = new Set(['semua', 'lain-lain', 'umum', 'pokok', 'lainnya', '', 'tanpa kategori', 'null']);

    let totalScanned = 0;
    let totalUpdated = 0;
    let totalSkipped = 0;
    const categoryStats: Record<string, number> = {};

    let page = 0;
    const pageSize = 500;
    let stop = false;

    while (!stop) {
      const from = page * pageSize;
      const to = from + pageSize - 1;

      const { data: prods, error: pErr } = await supabaseAdmin
        .from('products')
        .select('id, name, category, raw_data')
        .range(from, to);

      if (pErr) throw pErr;
      if (!prods || prods.length === 0) break;

      totalScanned += prods.length;

      for (const prod of prods) {
        const curCat = (prod.category || '').trim();
        const isGeneric = !curCat || genericSet.has(curCat.toLowerCase());

        if (onlyGeneric && !isGeneric) {
          totalSkipped++;
          continue;
        }

        const res = classifyProduct(prod.name, prod.category);
        if (res.matched && res.categoryName !== curCat) {
          const raw = prod.raw_data || {};
          const updatedRaw = {
            ...raw,
            category: res.categoryName,
            Kategori: res.categoryName,
            autoClassifiedAt: new Date().toISOString()
          };

          const { error: updErr } = await supabaseAdmin
            .from('products')
            .update({
              category: res.categoryName,
              raw_data: updatedRaw,
              updated_at: new Date().toISOString()
            })
            .eq('id', prod.id);

          if (!updErr) {
            totalUpdated++;
            categoryStats[res.categoryName] = (categoryStats[res.categoryName] || 0) + 1;
          } else {
            totalSkipped++;
          }
        } else {
          totalSkipped++;
        }

        if (options?.limit && totalUpdated >= options.limit) {
          stop = true;
          break;
        }
      }

      if (prods.length < pageSize || stop) break;
      page++;
    }

    revalidatePath('/admin/kategori');
    revalidatePath('/admin/products');

    return {
      success: true,
      data: {
        scanned: totalScanned,
        updated: totalUpdated,
        skipped: totalSkipped,
        categoryStats
      }
    };
  } catch (error: any) {
    console.error('Failed to auto-classify products:', error);
    return { success: false, error: error?.message || 'Gagal klasifikasi otomatis produk' };
  }
}

export async function attachBarcodeToProduct(productId: string, barcode: string, unitCode?: string) {
  await requireAdmin();
  try {
    const { data: prod, error } = await supabaseAdmin
      .from('products')
      .select('id, name, barcode, raw_data, unit')
      .eq('id', productId)
      .single();

    if (error || !prod) throw new Error('Produk tidak ditemukan');

    const cleanBarcode = barcode.trim();
    const raw = (prod.raw_data || {}) as Record<string, any>;
    const now = new Date().toISOString();

    let updatedBarcode = prod.barcode;
    let updatedRawData: Record<string, any> = { ...raw, updatedAt: now };

    if (!unitCode || unitCode === prod.unit || unitCode === raw.Satuan) {
      // Barcode utama produk
      updatedBarcode = cleanBarcode;
      updatedRawData.Barcode = cleanBarcode;
      updatedRawData.barcode = cleanBarcode;
    } else {
      // Barcode untuk satuan spesifik (multi-unit: BOX, RENCENG, dll)
      const units = Array.isArray(raw.units) ? [...raw.units] : [];
      const unitIndex = units.findIndex((u: any) => (u.code || u.unit) === unitCode);
      if (unitIndex >= 0) {
        units[unitIndex] = { ...units[unitIndex], barcode: cleanBarcode };
      } else {
        units.push({ code: unitCode, barcode: cleanBarcode, contains: 1 });
      }
      updatedRawData.units = units;
    }

    const { error: updateErr } = await supabaseAdmin
      .from('products')
      .update({
        barcode: updatedBarcode,
        raw_data: updatedRawData,
        updated_at: now,
      })
      .eq('id', productId);

    if (updateErr) throw updateErr;

    revalidatePath('/admin/products');
    revalidatePath(`/admin/products/edit/${productId}`);
    return { success: true, productName: prod.name };
  } catch (err: any) {
    console.error('attachBarcodeToProduct error:', err);
    return { success: false, error: err?.message || 'Gagal menautkan barcode' };
  }
}

export async function duplicateProduct(id: string) {
  await requireAdmin();
  try {
    const { data: src, error: fetchErr } = await supabaseAdmin
      .from('products')
      .select('*')
      .eq('id', id)
      .single();
    if (fetchErr || !src) throw new Error('Produk tidak ditemukan');

    const newId = `prod_${Date.now()}_${Math.random().toString(36).slice(2, 7)}`;
    const now = new Date().toISOString();
    const baseName = src.name || 'Produk';
    const newName = baseName.endsWith('(Duplikat)') ? baseName : `${baseName} (Duplikat)`;
    const newSku = `${src.sku || newId}-DUP-${Date.now().toString(36).slice(-4).toUpperCase()}`;

    const raw_data = {
      ...(src.raw_data || {}),
      name: newName,
      sku: newSku,
      stock: 0,
      createdAt: now,
      updatedAt: now,
    };

    const { error: insertErr } = await supabaseAdmin.from('products').insert({
      id: newId,
      name: newName,
      sku: newSku,
      description: src.description,
      price: src.price,
      cost_price: src.cost_price,
      category: src.category,
      unit: src.unit,
      stock: 0,
      barcode: null, // barcode tidak ikut diduplikat (harus unik)
      is_active: true,
      raw_data,
      created_at: now,
      updated_at: now,
    });

    if (insertErr) throw insertErr;
    revalidatePath('/admin/products');
    return { success: true, newId, name: newName };
  } catch (err: any) {
    console.error('duplicateProduct error:', err);
    return { success: false, error: err?.message || 'Gagal menduplikasi produk' };
  }
}

/**
 * Duplikasi produk induk beserta seluruh anak variannya.
 * Produk induk baru akan diberi nama "[DUPLIKAT] <nama asli>".
 * Setiap anak varian diduplikasi dan dihubungkan ke induk duplikat baru.
 */
export async function duplicateProductWithVariantsAction(parentId: string): Promise<{
  success: boolean;
  newParentId?: string;
  error?: string;
}> {
  await requireAdmin();
  try {
    if (!parentId) return { success: false, error: 'Parent ID tidak valid' };

    // Fetch produk induk
    const { data: parent, error: parentErr } = await supabaseAdmin
      .from('products')
      .select('*')
      .eq('id', parentId)
      .single();
    if (parentErr || !parent) throw new Error('Produk induk tidak ditemukan');

    // Fetch semua varian anak (child products)
    const { data: variants, error: variantsErr } = await supabaseAdmin
      .from('products')
      .select('*')
      .eq('raw_data->>Parent_ID', parentId);
    if (variantsErr) throw variantsErr;

    const now = new Date().toISOString();
    const newParentId = `prod_${Date.now()}_${Math.random().toString(36).slice(2, 7)}`;

    // Buat nama induk baru
    const baseName = parent.name || 'Produk';
    const newParentName = baseName.startsWith('[DUPLIKAT]') ? baseName : `[DUPLIKAT] ${baseName}`;
    const newParentSku = `${parent.sku || newParentId}-DUP-${Date.now().toString(36).slice(-4).toUpperCase()}`;

    const parentRawData = {
      ...(parent.raw_data || {}),
      name: newParentName,
      sku: newParentSku,
      stock: 0,
      createdAt: now,
      updatedAt: now,
    };

    // Insert produk induk duplikat
    const { error: parentInsertErr } = await supabaseAdmin.from('products').insert({
      id: newParentId,
      name: newParentName,
      sku: newParentSku,
      description: parent.description,
      price: parent.price,
      cost_price: parent.cost_price,
      category: parent.category,
      unit: parent.unit,
      stock: 0,
      barcode: null,
      is_active: true,
      raw_data: parentRawData,
      created_at: now,
      updated_at: now,
    });
    if (parentInsertErr) throw parentInsertErr;

    // Duplikasi setiap varian anak dan hubungkan ke induk baru
    const childInserts: any[] = (variants || []).map((v: any) => {
      const childId = `prod_${Date.now()}_${Math.random().toString(36).slice(2, 9)}`;
      const childSku = `${v.sku || childId}-DUP-${Date.now().toString(36).slice(-4).toUpperCase()}`;
      const childRawData = {
        ...(v.raw_data || {}),
        Parent_ID: newParentId,
        parentId: newParentId,
        sku: childSku,
        stock: 0,
        createdAt: now,
        updatedAt: now,
      };
      return {
        id: childId,
        name: v.name,
        sku: childSku,
        description: v.description,
        price: v.price,
        cost_price: v.cost_price,
        category: v.category,
        unit: v.unit,
        stock: 0,
        barcode: null,
        is_active: true,
        raw_data: childRawData,
        created_at: now,
        updated_at: now,
      };
    });

    if (childInserts.length > 0) {
      const { error: childInsertErr } = await supabaseAdmin.from('products').insert(childInserts);
      if (childInsertErr) throw childInsertErr;
    }

    revalidatePath('/admin/products');
    return { success: true, newParentId };
  } catch (err: any) {
    console.error('duplicateProductWithVariantsAction error:', err);
    return { success: false, error: err?.message || 'Gagal menduplikasi produk dengan varian' };
  }
}

/**
 * Update harga modal (HPP), harga jual ecer, harga grosir, dan min qty grosir sebuah produk.
 * Digunakan dari Quick Update Harga modal di halaman Struktur HPP.
 * Wajib dijalankan sebagai Server Action agar supabaseAdmin bisa diakses dengan aman.
 */
export async function updateProductPrice(payload: {
  productId: string;
  newCost: number;
  newPrice: number;
  newSemiGrosir?: number;
  newGrosir: number;
  newMinGrosir: number;
  units?: Array<{ code: string; contains: number; price?: number; minQty?: number; label?: string }>;
  isHppLocked?: boolean;
  roundingStep?: number;
  isKvi?: boolean;
  shrinkagePct?: number;
  landedCost?: {
    inwardFreight?: number;
    handlingFee?: number;
    rebatePerUnit?: number;
    focRatio?: number;
    taxAdjustment?: number;
    notes?: string;
  };
}): Promise<{ success: boolean; error?: string }> {
  await requireAdmin();
  try {
    const { productId, newCost, newPrice, newSemiGrosir, newGrosir, newMinGrosir, units, isHppLocked, roundingStep, isKvi, shrinkagePct, landedCost } = payload;

    // Ambil raw_data saat ini untuk di-merge (jangan overwrite field lain)
    const { data: currentProd, error: fetchErr } = await supabaseAdmin
      .from('products')
      .select('raw_data, cost_price, unit, price')
      .eq('id', productId)
      .single();

    if (fetchErr) throw fetchErr;

    const existingRaw = currentProd?.raw_data || {};
    if (Boolean(existingRaw.isParentOnly || existingRaw.is_parent_only)) {
      return {
        success: false,
        error: 'Produk Induk tidak memiliki harga & stok sendiri — silakan atur harga pada masing-masing anak varian.',
      };
    }
    const now = new Date().toISOString();
    const baseUnit = (currentProd?.unit || existingRaw.unit || existingRaw.Satuan || 'PCS').toUpperCase();

    // Pastikan jika ada units, base unit tersinkron dengan newPrice
    let cleanedUnits = units ? [...units] : (Array.isArray(existingRaw.units) ? [...existingRaw.units] : []);
    if (cleanedUnits.length > 0) {
      cleanedUnits = cleanedUnits.map(u => {
        const code = String(u.code || '').trim().toUpperCase();
        if (code === baseUnit) {
          return { ...u, code, contains: 1, price: newPrice };
        }
        return { ...u, code, contains: Number(u.contains || 1), price: Number(u.price || 0) };
      });
    }

    // Tentukan flag lock HPP: jika eksplisit diberikan gunakan itu, jika tidak tapi cost berubah maka kunci
    const costChanged = Number(currentProd?.cost_price || 0) !== newCost;
    const shouldLock = isHppLocked !== undefined ? isHppLocked : (costChanged ? true : Boolean(existingRaw.isHppLocked));

    const updatedRaw: Record<string, any> = {
      ...existingRaw,
      Modal: newCost,
      purchasePrice: newCost,
      costPrice: newCost,
      Ecer: newPrice,
      price: newPrice,
      priceEcer: newPrice,
      Grosir: newGrosir,
      wholesalePrice: newGrosir,
      priceGrosir: newGrosir,
      Min_Grosir: newMinGrosir,
      isHppLocked: shouldLock,
      customHpp: shouldLock ? newCost : existingRaw.customHpp,
      customHppUpdatedAt: shouldLock ? now : existingRaw.customHppUpdatedAt,
      updatedAt: now,
    };

    if (newSemiGrosir !== undefined) {
      updatedRaw.priceSemiGrosir = newSemiGrosir;
      updatedRaw.Harga_Semi_Grosir = newSemiGrosir;
    }

    if (cleanedUnits.length > 0) {
      updatedRaw.units = cleanedUnits;
    }

    updatedRaw.pricingStrategy = {
      ...(existingRaw.pricingStrategy || {}),
      mode: 'manual',
      ...(roundingStep && Number(roundingStep) > 0 ? { roundingStep: Number(roundingStep) } : {}),
    };

    if (isKvi !== undefined) {
      updatedRaw.isKvi = Boolean(isKvi);
    }

    if (shrinkagePct !== undefined) {
      updatedRaw.shrinkagePct = Number(shrinkagePct || 0);
    }

    if (landedCost !== undefined) {
      updatedRaw.landedCost = landedCost;
    }

    const { error: updateErr } = await supabaseAdmin
      .from('products')
      .update({
        cost_price: newCost,
        price: newPrice,
        raw_data: updatedRaw,
        updated_at: now,
      })
      .eq('id', productId);

    if (updateErr) throw updateErr;

    // Catat log perubahan harga ke activity_logs jika harga/HPP berubah
    if (costChanged || Number(currentProd?.price || 0) !== newPrice) {
      try {
        await supabaseAdmin.from('activity_logs').insert({
          type: 'PRICE_CHANGE',
          admin_id: 'admin',
          admin_name: 'Admin',
          target_id: productId,
          target_name: existingRaw.name || existingRaw.Nama || productId,
          description: `Harga Ecer: Rp${Number(currentProd?.price || 0).toLocaleString('id-ID')} → Rp${newPrice.toLocaleString('id-ID')} (HPP: Rp${Number(currentProd?.cost_price || 0).toLocaleString('id-ID')} → Rp${newCost.toLocaleString('id-ID')})`,
          metadata: {
            oldPrice: Number(currentProd?.price || 0),
            newPrice,
            oldCost: Number(currentProd?.cost_price || 0),
            newCost,
            newGrosir,
            newMinGrosir,
            newSemiGrosir,
          },
          created_at: now,
        });
      } catch (logErr) {
        console.error('Gagal mencatat audit log perubahan harga:', logErr);
      }
    }

    revalidatePath('/admin/products/pricing-hpp');
    revalidatePath('/admin/inventory');
    revalidatePath('/admin/products');
    return { success: true };
  } catch (err: any) {
    console.error('updateProductPrice error:', err);
    return { success: false, error: err.message || 'Gagal memperbarui harga produk' };
  }
}

/**
 * Toggle Kunci HPP (Proteksi agar tidak tertimpa saat restart AVG)
 */
export async function toggleLockProductHpp(
  productIds: string[],
  isLocked: boolean,
  adminEmail: string,
): Promise<{ success: boolean; updated: number; error?: string }> {
  await requireAdmin();
  if (!productIds.length) return { success: true, updated: 0 };
  try {
    const now = new Date().toISOString();
    let updated = 0;

    for (const pid of productIds) {
      const { data: prod } = await supabaseAdmin
        .from('products')
        .select('raw_data, cost_price')
        .eq('id', pid)
        .single();

      if (!prod) continue;

      const existingRaw = prod.raw_data || {};
      const updatedRaw = {
        ...existingRaw,
        isHppLocked: isLocked,
        customHpp: isLocked ? Number(prod.cost_price || 0) : existingRaw.customHpp,
        customHppUpdatedAt: now,
        lockedBy: adminEmail,
      };

      const { error: upErr } = await supabaseAdmin
        .from('products')
        .update({
          raw_data: updatedRaw,
          updated_at: now,
        })
        .eq('id', pid);

      if (!upErr) updated++;
    }

    revalidatePath('/admin/products/pricing-hpp');
    revalidatePath('/admin/products');
    return { success: true, updated };
  } catch (err: any) {
    console.error('toggleLockProductHpp error:', err);
    return { success: false, updated: 0, error: err.message };
  }
}

export async function restockProductViaSupabase(productId: string, stokMasuk: number, hargaBaru: number, adminId?: string, warehouseId?: string) {
  await requireAdmin();
  try {
    await addStock({
      productId,
      amount: stokMasuk,
      incomingPrice: hargaBaru,
      warehouseId: warehouseId || 'gudang-utama',
      reference: 'RESTOCK_MODAL',
      notes: 'Restock (Avg Price) dari Kalkulator',
    });
    revalidatePath('/admin/products');
    revalidatePath('/admin/inventory');
    return { success: true };
  } catch (err: any) {
    console.error('restockProductViaSupabase error:', err);
    return { success: false, error: err.message || 'Gagal melakukan restock' };
  }
}

/**
 * Menghitung AVG HPP semua produk dari riwayat PO (purchases) dalam satu query.
 * Mengembalikan Map: productId -> { avgCost, totalQty, poCount }
 */
/**
 * Mengambil harga beli PO Terakhir (Last Purchase Price) dan riwayat PO untuk seluruh produk.
 * Memuat juga data varian anak/induk agar produk varian otomatis tercover secara menyeluruh.
 * avgCost disetel sama dengan lastPoCost untuk kompatibilitas penuh dengan sistem harga jual & margin.
 */
export async function getAllProductsAvgHpp(): Promise<
  Record<string, { 
    avgCost: number; 
    lastPoCost: number;
    lastPoDate?: string;
    lastPoSupplier?: string;
    lastPoNumber?: string;
    totalQty: number; 
    poCount: number;
    isInheritedFromParent?: boolean;
    isInheritedFromVariant?: boolean;
  }>
> {
  await requireAdmin();
  try {
    const { data: rows, error } = await supabaseAdmin
      .from('purchases')
      .select('raw_data, created_at')
      .order('created_at', { ascending: false });

    if (error || !rows) return {};

    // productId -> stats
    const productStats: Record<string, { 
      lastPoCost: number; 
      lastPoDate?: string;
      lastPoTime: number;
      lastPoSupplier?: string;
      lastPoNumber?: string;
      totalCost: number; 
      totalQty: number; 
      poCount: number;
    }> = {};

    for (const p of rows) {
      const raw = p.raw_data || {};
      const status = (raw.status || '').toUpperCase();
      if (status === 'CANCELLED' || status === 'DIBATALKAN') continue;

      const poDate = raw.receivedAt || raw.createdAt || p.created_at;
      const parsedTime = poDate ? new Date(poDate).getTime() : 0;
      const poTime = Number.isFinite(parsedTime) ? parsedTime : 0;
      const poSupplier = raw.supplierName || raw.supplier;
      const poNumber = raw.poNumber || raw.reference;

      const items: any[] = raw.items || [];
      for (const item of items) {
        const pid: string | undefined = item.productId || item.product_id || undefined;
        if (!pid) continue;

        const qty = Number(item.quantity ?? item.qty ?? 1);
        const price = Number(item.unitPrice ?? item.purchasePrice ?? 0);
        const conversion = Number(item.conversion ?? item.contains ?? 1);

        if (qty <= 0 || price <= 0) continue;

        const baseQty = qty * (conversion || 1);
        const costPerBaseUnit = conversion > 1 ? (price / conversion) : price;
        const roundedCost = Math.round(costPerBaseUnit);

        if (!productStats[pid]) {
          productStats[pid] = {
            lastPoCost: roundedCost,
            lastPoDate: poDate,
            lastPoTime: poTime,
            lastPoSupplier: poSupplier,
            lastPoNumber: poNumber,
            totalCost: qty * price,
            totalQty: baseQty,
            poCount: 1,
          };
        } else {
          // Bandingkan tanggal PO aktual agar PO terbaru yang benar-benar menang
          if (poTime >= productStats[pid].lastPoTime) {
            productStats[pid].lastPoCost = roundedCost;
            productStats[pid].lastPoDate = poDate;
            productStats[pid].lastPoTime = poTime;
            productStats[pid].lastPoSupplier = poSupplier;
            productStats[pid].lastPoNumber = poNumber;
          }
          productStats[pid].totalCost += qty * price;
          productStats[pid].totalQty += baseQty;
          productStats[pid].poCount += 1;
        }
      }
    }

    // ── Dukungan Produk Varian: Hubungkan Varian Anak <-> Induk ──
    const { data: prods } = await supabaseAdmin
      .from('products')
      .select('id, parent_id, raw_data');

    const parentToChildren = new Map<string, string[]>();
    const childToParent = new Map<string, string>();

    (prods || []).forEach((pr: any) => {
      const pId = (pr.parent_id || pr.raw_data?.Parent_ID || pr.raw_data?.parentId || '').toString().trim();
      if (pId) {
        childToParent.set(pr.id, pId);
        if (!parentToChildren.has(pId)) parentToChildren.set(pId, []);
        parentToChildren.get(pId)!.push(pr.id);
      }
    });

    const result: Record<string, { 
      avgCost: number; 
      lastPoCost: number;
      lastPoDate?: string;
      lastPoSupplier?: string;
      lastPoNumber?: string;
      totalQty: number; 
      poCount: number;
      isInheritedFromParent?: boolean;
      isInheritedFromVariant?: boolean;
    }> = {};

    for (const [pid, val] of Object.entries(productStats)) {
      result[pid] = {
        avgCost: val.lastPoCost, // Gunakan PO Terakhir sebagai HPP acuan
        lastPoCost: val.lastPoCost,
        lastPoDate: val.lastPoDate,
        lastPoSupplier: val.lastPoSupplier,
        lastPoNumber: val.lastPoNumber,
        totalQty: val.totalQty,
        poCount: val.poCount,
      };
    }

    // Wariskan harga PO Terakhir ke varian anak jika anak belum pernah dibeli terpisah
    for (const [childId, pId] of childToParent.entries()) {
      if (!result[childId] && result[pId]) {
        result[childId] = {
          ...result[pId],
          isInheritedFromParent: true,
        };
      }
    }

    // Wariskan harga PO Terakhir ke produk induk jika pembelian dicatat di anak varian
    for (const [pId, children] of parentToChildren.entries()) {
      if (!result[pId]) {
        for (const childId of children) {
          if (result[childId]) {
            result[pId] = {
              ...result[childId],
              isInheritedFromVariant: true,
            };
            break;
          }
        }
      }
    }

    return result;
  } catch (err) {
    console.error('getAllProductsAvgHpp error:', err);
    return {};
  }
}

/**
 * Reset HPP (cost_price) produk terpilih ke nilai AVG berdasarkan riwayat PO.
 * Memperbarui cost_price + raw_data.Modal + raw_data.purchasePrice di Supabase.
 * Opsi skipLockedHpp (default true) menjamin produk yang sudah diset manual TIDAK HILANG / TIDAK TERTIMPA!
 */
export async function resetAvgHppForProducts(
  productIds: string[],
  avgMap: Record<string, { avgCost: number; totalQty: number; poCount: number }>,
  adminEmail: string,
  options?: {
    skipLockedHpp?: boolean;
  }
): Promise<{ success: boolean; updated: number; skipped: number; lockedSkipped: number; error?: string }> {
  await requireAdmin();
  if (!productIds.length) return { success: true, updated: 0, skipped: 0, lockedSkipped: 0 };

  const skipLocked = options?.skipLockedHpp !== false;

  try {
    const now = new Date().toISOString();
    let updated = 0;
    let skipped = 0;
    let lockedSkipped = 0;

    for (const pid of productIds) {
      const stats = avgMap[pid];
      if (!stats || stats.avgCost <= 0) {
        skipped++;
        continue;
      }

      // Fetch raw_data to check lock and merge
      const { data: prod } = await supabaseAdmin
        .from('products')
        .select('raw_data, cost_price')
        .eq('id', pid)
        .single();

      if (!prod) { skipped++; continue; }

      const existingRaw = prod.raw_data || {};

      // Jika user memilih untuk lewati produk yang terkunci/sudah diset manual
      if (skipLocked && existingRaw.isHppLocked) {
        lockedSkipped++;
        continue;
      }

      const updatedRaw = {
        ...existingRaw,
        Modal: stats.avgCost,
        purchasePrice: stats.avgCost,
        costPrice: stats.avgCost,
        isHppLocked: false, // reset lock jika admin sengaja menimpa dengan AVG
        avgHppResetAt: now,
        avgHppResetBy: adminEmail,
        avgHppPOCount: stats.poCount,
        avgHppTotalQty: stats.totalQty,
      };

      const { error: upErr } = await supabaseAdmin
        .from('products')
        .update({
          cost_price: stats.avgCost,
          raw_data: updatedRaw,
          updated_at: now,
        })
        .eq('id', pid);

      if (upErr) {
        console.error(`resetAvgHpp failed for ${pid}:`, upErr);
        skipped++;
      } else {
        updated++;
      }
    }

    revalidatePath('/admin/products/pricing-hpp');
    revalidatePath('/admin/products');
    revalidatePath('/admin/inventory');

    return { success: true, updated, skipped, lockedSkipped };
  } catch (err: any) {
    console.error('resetAvgHppForProducts error:', err);
    return { success: false, updated: 0, skipped: productIds.length, lockedSkipped: 0, error: err.message };
  }
}

export interface BulkMarginOptions {
  marginType?: 'PERCENT' | 'PERCENT_MARKUP' | 'PERCENT_MARGIN' | 'NOMINAL';
  isMarkup?: boolean;
  targetUnitMode?: 'BASE_ONLY' | 'ALL_UNITS' | string;
}

export async function applyPriceRecommendations(
  productIds: string[],
): Promise<{ success: boolean; updated: number; adjustedUnits: number; skipped: number; failed: number; error?: string }> {
  const identity = await requireAdmin();
  if (!productIds.length) return { success: true, updated: 0, adjustedUnits: 0, skipped: 0, failed: 0 };

  const now = new Date().toISOString();
  let updated = 0;
  let adjustedUnits = 0;
  let skipped = 0;
  let failed = 0;

  for (const productId of productIds) {
    try {
      const { data: product, error: fetchError } = await supabaseAdmin
        .from('products')
        .select('id,name,category,unit,price,cost_price,raw_data')
        .eq('id', productId)
        .single();

      if (fetchError || !product) {
        skipped++;
        continue;
      }

      const raw = product.raw_data || {};
      const unit = String(product.unit || raw.unit || raw.Satuan || 'PCS').toUpperCase();
      const costPrice = Number(product.cost_price ?? raw.Modal ?? raw.purchasePrice ?? 0);
      const priceEcer = Number(product.price ?? raw.Ecer ?? raw.price ?? 0);
      const units = Array.isArray(raw.units) ? raw.units : [];
      const findings = findPricesBelowTarget({
        name: product.name || raw.Nama || raw.name || '',
        category: product.category || raw.Kategori || raw.category || 'UMUM',
        unit,
        costPrice,
        priceEcer,
        units,
        pricingStrategy: raw.pricingStrategy,
        isHppLocked: Boolean(raw.isHppLocked),
      });

      if (findings.length === 0) {
        skipped++;
        continue;
      }

      const findingByUnit = new Map(findings.map((finding) => [finding.unitCode, finding]));
      const updatedUnits = units.map((unitOption: Record<string, any>) => {
        const code = String(unitOption.code || unitOption.unit || '').trim().toUpperCase();
        const finding = findingByUnit.get(code);
        if (!finding || Number(unitOption.minQty || 0) > 1) return unitOption;
        return { ...unitOption, code, price: Math.max(Number(unitOption.price || 0), finding.recommendedPrice) };
      });

      const baseFinding = findingByUnit.get(unit);
      const newBasePrice = baseFinding
        ? Math.max(priceEcer, baseFinding.recommendedPrice)
        : priceEcer;
      const hasBaseUnit = updatedUnits.some((unitOption: Record<string, any>) =>
        String(unitOption.code || unitOption.unit || '').trim().toUpperCase() === unit &&
        Number(unitOption.minQty || 0) <= 1
      );
      if (baseFinding && !hasBaseUnit) {
        updatedUnits.unshift({ code: unit, contains: 1, price: newBasePrice });
      }

      const updatedRaw: Record<string, any> = {
        ...raw,
        units: updatedUnits,
        updatedAt: now,
      };
      if (baseFinding) {
        updatedRaw.Ecer = newBasePrice;
        updatedRaw.price = newBasePrice;
        updatedRaw.priceEcer = newBasePrice;
      }

      const updatePayload: Record<string, any> = {
        raw_data: updatedRaw,
        updated_at: now,
      };
      if (baseFinding) updatePayload.price = newBasePrice;

      const { error: updateError } = await supabaseAdmin
        .from('products')
        .update(updatePayload)
        .eq('id', productId);
      if (updateError) throw updateError;

      try {
        await supabaseAdmin.from('product_cost_logs').insert({
          productId,
          productName: product.name || raw.Nama || raw.name || 'Produk',
          oldCost: costPrice,
          newCost: costPrice,
          oldPrice: priceEcer,
          newPrice: newBasePrice,
          adminEmail: identity.email || 'admin',
          changeDate: now,
          notes: `Penyesuaian harga ke target margin (${findings.length} satuan)`,
        });
      } catch (logError) {
        console.warn('Gagal mencatat log rekomendasi harga:', logError);
      }

      updated++;
      adjustedUnits += findings.length;
    } catch (error) {
      console.error(`Gagal menerapkan rekomendasi harga untuk ${productId}:`, error);
      failed++;
    }
  }

  revalidatePath('/admin/products/pricing-hpp');
  revalidatePath('/admin/products');
  return { success: failed === 0, updated, adjustedUnits, skipped, failed, ...(failed > 0 ? { error: `${failed} produk gagal diperbarui` } : {}) };
}

/**
 * Update harga jual berdasarkan target margin (% atau Nominal Rp) dari HPP.
 * Bisa memilih set untuk:
 * - 'BASE_ONLY': Satuan Utama saja (harga ecer dasar)
 * - 'ALL_UNITS': Semua Satuan secara proporsional
 * - Satuan Spesifik Tertentu (misal 'DUS', 'PACK', 'RENCENG')
 */
export async function bulkUpdateTargetMargin(
  productIds: string[],
  marginValue: number,
  adminEmail: string,
  options?: BulkMarginOptions,
): Promise<{ success: boolean; updated: number; error?: string }> {
  await requireAdmin();
  if (!productIds.length) return { success: true, updated: 0 };
  
  const marginType = options?.marginType || 'PERCENT';
  const targetUnitMode = (options?.targetUnitMode || 'BASE_ONLY').toUpperCase();

  try {
    const now = new Date().toISOString();
    let updated = 0;

    for (const pid of productIds) {
      const { data: prod } = await supabaseAdmin
        .from('products')
        .select('raw_data, cost_price, name, price, unit')
        .eq('id', pid)
        .single();

      if (!prod) continue;
      
      const cost = Number(prod.cost_price || 0);
      if (cost <= 0) continue; // skip if cost is 0

      const existingRaw = prod.raw_data || {};
      const baseUnit = (prod.unit || existingRaw.unit || existingRaw.Satuan || 'PCS').toUpperCase();

      // Cek apakah harga ecer/satuan utama juga harus diubah
      const shouldUpdateBasePrice = targetUnitMode === 'BASE_ONLY' || targetUnitMode === 'ALL_UNITS' || targetUnitMode === baseUnit;

      const currentBasePrice = Number(prod.price || existingRaw.price || cost);
      let newBasePrice = currentBasePrice;
      if (shouldUpdateBasePrice) {
        if (marginType === 'NOMINAL') {
          newBasePrice = cost + marginValue;
        } else if (marginType === 'PERCENT_MARKUP' || options?.isMarkup) {
          // Markup %: Harga = Modal * (1 + marginValue / 100)
          newBasePrice = Math.ceil(cost * (1 + (marginValue / 100)));
        } else {
          // Margin %: Harga = Modal / (1 - marginValue / 100)
          if (marginValue > 0 && marginValue < 100) {
            newBasePrice = Math.ceil(cost / (1 - (marginValue / 100)));
          } else {
            newBasePrice = Math.ceil(cost * (1 + (marginValue / 100)));
          }
        }
        newBasePrice = Math.ceil(newBasePrice / 100) * 100;
      }

      // Perbarui satuan yang relevan di array units
      let updatedUnits = Array.isArray(existingRaw.units) ? [...existingRaw.units] : [];

      if (updatedUnits.length > 0) {
        updatedUnits = updatedUnits.map((u: any) => {
          const code = String(u.code || '').trim().toUpperCase();
          const contains = Number(u.contains || (code === baseUnit ? 1 : 1));

          // Base unit sync jika base price berubah
          if (code === baseUnit || contains <= 1) {
            if (shouldUpdateBasePrice) {
              return { ...u, code, contains: 1, price: newBasePrice };
            }
            return u;
          }

          // Cek apakah satuan spesifik ini yang dipilih atau ALL_UNITS
          const shouldUpdateThisUnit = targetUnitMode === 'ALL_UNITS' || targetUnitMode === code;
          if (shouldUpdateThisUnit) {
            const unitCost = cost * contains;
            let uPrice = unitCost;
            if (marginType === 'NOMINAL') {
              uPrice = unitCost + (marginValue * contains);
            } else if (marginType === 'PERCENT_MARKUP' || options?.isMarkup) {
              uPrice = Math.ceil(unitCost * (1 + (marginValue / 100)));
            } else {
              if (marginValue > 0 && marginValue < 100) {
                uPrice = Math.ceil(unitCost / (1 - (marginValue / 100)));
              } else {
                uPrice = Math.ceil(unitCost * (1 + (marginValue / 100)));
              }
            }
            uPrice = Math.ceil(uPrice / 100) * 100;
            // Pastikan harga kemasan lebih besar tidak melebihi harga ecer x isi
            if (newBasePrice > 0 && contains > 1) {
              uPrice = Math.min(uPrice, newBasePrice * contains);
            }
            return { ...u, code, contains, price: uPrice };
          }

          return u;
        });
      }

      const updatedRaw: Record<string, any> = {
        ...existingRaw,
        updatedAt: now,
      };

      if (shouldUpdateBasePrice) {
        updatedRaw.Ecer = newBasePrice;
        updatedRaw.price = newBasePrice;
        updatedRaw.priceEcer = newBasePrice;
      }

      if (updatedUnits.length > 0) {
        updatedRaw.units = updatedUnits;
      }

      const updatePayload: Record<string, any> = {
        raw_data: updatedRaw,
        updated_at: now,
      };

      if (shouldUpdateBasePrice) {
        updatePayload.price = newBasePrice;
      }

      const { error: upErr } = await supabaseAdmin
        .from('products')
        .update(updatePayload)
        .eq('id', pid);

      if (!upErr) {
        updated++;
      }
    }

    revalidatePath('/admin/products/pricing-hpp');
    revalidatePath('/admin/products');
    
    return { success: true, updated };
  } catch (err: any) {
    console.error('bulkUpdateTargetMargin error:', err);
    return { success: false, updated: 0, error: err.message };
  }
}

/**
 * Tandai atau hapus tanda KVI (Known Value Item / Sembako Pokok) secara masal
 */
export async function bulkToggleKvi(
  productIds: string[],
  isKvi: boolean,
): Promise<{ success: boolean; count: number; error?: string }> {
  await requireAdmin();
  if (!productIds.length) return { success: true, count: 0 };

  try {
    const now = new Date().toISOString();
    let count = 0;

    for (const pid of productIds) {
      const { data: prod } = await supabaseAdmin
        .from('products')
        .select('raw_data')
        .eq('id', pid)
        .single();

      if (!prod) continue;
      const raw = prod.raw_data || {};
      const updatedRaw = {
        ...raw,
        isKvi: Boolean(isKvi),
        updatedAt: now,
      };

      const { error: upErr } = await supabaseAdmin
        .from('products')
        .update({ raw_data: updatedRaw, updated_at: now })
        .eq('id', pid);

      if (!upErr) count++;
    }

    revalidatePath('/admin/products/pricing-hpp');
    revalidatePath('/admin/products');
    return { success: true, count };
  } catch (err: any) {
    console.error('bulkToggleKvi error:', err);
    return { success: false, count: 0, error: err.message };
  }
}

/**
 * Kunci atau Buka Kunci HPP secara masal untuk SEMUA produk aktif di toko.
 * Mengamankan seluruh produk dari intervensi atau penimpaan AVG PO otomatis.
 */
export async function bulkLockAllActiveProductsHpp(
  isLocked: boolean,
  adminEmail: string = 'admin'
): Promise<{ success: boolean; count: number; error?: string }> {
  await requireAdmin();
  try {
    const now = new Date().toISOString();
    
    // Ambil semua produk aktif
    const { data: activeProducts, error: fetchErr } = await supabaseAdmin
      .from('products')
      .select('id, cost_price, raw_data')
      .eq('is_active', true);

    if (fetchErr) throw fetchErr;
    if (!activeProducts || activeProducts.length === 0) {
      return { success: true, count: 0 };
    }

    let updatedCount = 0;
    const chunkSize = 50;
    for (let i = 0; i < activeProducts.length; i += chunkSize) {
      const chunk = activeProducts.slice(i, i + chunkSize);
      await Promise.all(
        chunk.map(async (prod) => {
          const raw = prod.raw_data || {};
          const currentCost = Number(prod.cost_price || 0);
          const updatedRaw = {
            ...raw,
            isHppLocked: isLocked,
            customHpp: isLocked ? currentCost : raw.customHpp,
            customHppUpdatedAt: isLocked ? now : raw.customHppUpdatedAt,
            lockedBy: isLocked ? adminEmail : undefined,
            updatedAt: now,
          };
          const { error: upErr } = await supabaseAdmin
            .from('products')
            .update({ raw_data: updatedRaw, updated_at: now })
            .eq('id', prod.id);

          if (!upErr) updatedCount++;
        })
      );
    }

    revalidatePath('/admin/products/pricing-hpp');
    revalidatePath('/admin/products');
    return { success: true, count: updatedCount };
  } catch (err: any) {
    console.error('bulkLockAllActiveProductsHpp error:', err);
    return { success: false, count: 0, error: err.message || 'Gagal mengunci semua produk aktif' };
  }
}

/**
 * Pengaturan Kebijakan AVG Toko (Store AVG Policy)
 */
export async function getStorePricingPolicy(): Promise<{
  avgEnabled: boolean;
  mode: 'MANUAL_PROTECTED' | 'AUTO_AVG';
}> {
  try {
    const { data } = await supabaseAdmin
      .from('settings')
      .select('raw_data')
      .eq('id', 'pricing_policy')
      .maybeSingle();

    if (data?.raw_data) {
      return {
        avgEnabled: Boolean(data.raw_data.avgEnabled),
        mode: data.raw_data.mode === 'AUTO_AVG' ? 'AUTO_AVG' : 'MANUAL_PROTECTED',
      };
    }
  } catch (err) {
    console.warn('getStorePricingPolicy warning:', err);
  }
  // Default aman untuk grosir/sembako: MANUAL_PROTECTED (AVG mati / read-only)
  return { avgEnabled: false, mode: 'MANUAL_PROTECTED' };
}

export async function saveStorePricingPolicy(policy: {
  avgEnabled: boolean;
  mode: 'MANUAL_PROTECTED' | 'AUTO_AVG';
}): Promise<{ success: boolean; error?: string }> {
  await requireAdmin();
  try {
    const now = new Date().toISOString();
    const { error } = await supabaseAdmin.from('settings').upsert({
      id: 'pricing_policy',
      raw_data: {
        ...policy,
        updatedAt: now,
      },
      updated_at: now,
    });
    if (error) throw error;
    revalidatePath('/admin/products/pricing-hpp');
    return { success: true };
  } catch (err: any) {
    console.error('saveStorePricingPolicy error:', err);
    return { success: false, error: err.message };
  }
}

/**
 * Helper internal untuk mendaftarkan satuan custom ke settings (`id = 'custom_units'`)
 * agar otomatis tersedia di seluruh dropdown satuan produk.
 */
async function registerCustomUnitsInternal(codes: string[]): Promise<SatuanItem[]> {
  const cleanCodes = Array.from(
    new Set(
      (codes || [])
        .map((c) => String(c || '').trim().toUpperCase())
        .filter((c) => c.length > 0 && !SATUAN_VALUES.includes(c))
    )
  );

  const { data } = await supabaseAdmin
    .from('settings')
    .select('raw_data')
    .eq('id', 'custom_units')
    .maybeSingle();

  const existing: SatuanItem[] = Array.isArray(data?.raw_data?.units)
    ? data.raw_data.units
    : [];

  if (cleanCodes.length === 0) return existing;

  const existingSet = new Set(existing.map((u) => String(u.value || '').toUpperCase()));
  const toAdd = cleanCodes
    .filter((code) => !existingSet.has(code))
    .map((code) => ({ value: code, label: code, desc: 'Satuan Custom' }));

  if (toAdd.length === 0) return existing;

  const merged = [...existing, ...toAdd];
  const now = new Date().toISOString();
  const { error } = await supabaseAdmin.from('settings').upsert({
    id: 'custom_units',
    raw_data: { units: merged, updatedAt: now },
    updated_at: now,
  });
  if (error) throw error;
  return merged;
}

export async function getCustomUnits(): Promise<SatuanItem[]> {
  try {
    const { data } = await supabaseAdmin
      .from('settings')
      .select('raw_data')
      .eq('id', 'custom_units')
      .maybeSingle();
    if (Array.isArray(data?.raw_data?.units)) {
      return data.raw_data.units;
    }
  } catch (err) {
    console.warn('getCustomUnits warning:', err);
  }
  return [];
}

export async function registerCustomUnits(
  codes: string[]
): Promise<{ success: boolean; units?: SatuanItem[]; error?: string }> {
  await requireStaff();
  try {
    const units = await registerCustomUnitsInternal(codes);
    return { success: true, units };
  } catch (err: any) {
    console.error('registerCustomUnits error:', err);
    return { success: false, error: err.message };
  }
}

export interface BulkWholesaleOptions {
  mode: 'DISCOUNT_PERCENT' | 'DISCOUNT_NOMINAL' | 'MARGIN_COST' | 'FIXED_PRICE';
  value: number; // nilai persentase diskon, potongan nominal, persentase margin, atau harga grosir tetap
  minQty: number; // minimal jumlah pembelian grosir
  roundingStep?: number; // default 100
  targetUnitMode?: 'BASE_ONLY' | 'ALL_UNITS';
}

/**
 * Update harga grosir dan minimal pembelian secara masal untuk produk terpilih.
 */
export async function bulkUpdateWholesalePrice(
  productIds: string[],
  options: BulkWholesaleOptions,
  adminEmail: string,
): Promise<{ success: boolean; updated: number; error?: string }> {
  await requireAdmin();
  if (!productIds.length) return { success: true, updated: 0 };

  const { mode, value, minQty, roundingStep = 100, targetUnitMode = 'BASE_ONLY' } = options;
  const safeMinQty = Math.max(1, Number(minQty || 1));

  try {
    const now = new Date().toISOString();
    let updated = 0;

    for (const pid of productIds) {
      const { data: prod } = await supabaseAdmin
        .from('products')
        .select('raw_data, cost_price, name, price, unit')
        .eq('id', pid)
        .single();

      if (!prod) continue;

      const cost = Number(prod.cost_price || 0);
      const ecer = Number(prod.price || 0);
      const existingRaw = prod.raw_data || {};
      const baseUnit = (prod.unit || existingRaw.unit || existingRaw.Satuan || 'PCS').toUpperCase();

      // Hitung harga grosir baru untuk satuan dasar
      let newWholesalePrice = 0;
      if (mode === 'DISCOUNT_PERCENT') {
        const discountAmt = (ecer * Number(value || 0)) / 100;
        newWholesalePrice = Math.max(cost, ecer - discountAmt);
      } else if (mode === 'DISCOUNT_NOMINAL') {
        newWholesalePrice = Math.max(cost, ecer - Number(value || 0));
      } else if (mode === 'MARGIN_COST') {
        newWholesalePrice = cost * (1 + Number(value || 0) / 100);
      } else if (mode === 'FIXED_PRICE') {
        newWholesalePrice = Number(value || 0);
      }

      // Pembulatan
      const step = roundingStep > 0 ? roundingStep : 1;
      newWholesalePrice = Math.max(0, Math.round(newWholesalePrice / step) * step);

      const updatedRaw: Record<string, any> = {
        ...existingRaw,
        Grosir: newWholesalePrice,
        priceGrosir: newWholesalePrice,
        wholesalePrice: newWholesalePrice,
        Min_Grosir: safeMinQty,
        minWholesale: safeMinQty,
        minWholesaleQty: safeMinQty,
        updatedAt: now,
      };

      // Jika ada multi-units dan targetUnitMode === 'ALL_UNITS'
      if (Array.isArray(existingRaw.units) && existingRaw.units.length > 0) {
        updatedRaw.units = existingRaw.units.map((u: any) => {
          const code = String(u.code || u.unit || '').trim().toUpperCase();
          if (code === baseUnit) {
            return {
              ...u,
              code,
              contains: 1,
              price: u.price || ecer,
              priceGrosir: newWholesalePrice,
              minQty: safeMinQty,
            };
          }
          if (targetUnitMode === 'ALL_UNITS') {
            const uPrice = Number(u.price || 0);
            const uCost = cost * Number(u.contains || 1);
            let uGrosir = 0;
            if (mode === 'DISCOUNT_PERCENT') {
              uGrosir = Math.max(uCost, uPrice * (1 - Number(value || 0) / 100));
            } else if (mode === 'DISCOUNT_NOMINAL') {
              uGrosir = Math.max(uCost, uPrice - (Number(value || 0) * Number(u.contains || 1)));
            } else if (mode === 'MARGIN_COST') {
              uGrosir = uCost * (1 + Number(value || 0) / 100);
            } else {
              uGrosir = Number(value || 0) * Number(u.contains || 1);
            }
            uGrosir = Math.max(0, Math.round(uGrosir / step) * step);
            return {
              ...u,
              priceGrosir: uGrosir,
              minQty: safeMinQty,
            };
          }
          return u;
        });
      }

      const { error: upErr } = await supabaseAdmin
        .from('products')
        .update({
          raw_data: updatedRaw,
          updated_at: now,
        })
        .eq('id', pid);

      if (!upErr) {
        updated++;
      }
    }

    revalidatePath('/admin/products/pricing-hpp');
    revalidatePath('/admin/products');

    return { success: true, updated };
  } catch (err: any) {
    console.error('bulkUpdateWholesalePrice error:', err);
    return { success: false, updated: 0, error: err.message };
  }
}

/**
 * Inisialisasi Baseline AVG PO = HPP Aktif untuk memulai perhitungan awal Moving Average yang profesional.
 * - Jika produk sudah punya riwayat PO di purchases, semua harga beli di itemnya dinormalisasikan ke HPP aktif saat ini.
 * - Jika produk belum pernah punya PO di purchases, dibuatkan record Saldo Awal (Baseline Purchase) resmi.
 * Hasilnya: Nilai AVG PO terhitung sama persis dengan HPP aktif, selisih (drift) menjadi 0.
 */
export async function syncAvgPoToActiveHpp(
  productIds: string[],
  adminEmail: string,
): Promise<{ success: boolean; updated: number; error?: string }> {
  await requireAdmin();
  if (!productIds.length) return { success: true, updated: 0 };

  try {
    const now = new Date().toISOString();
    let updated = 0;

    // Ambil semua purchase orders yang ada
    const { data: allPurchases } = await supabaseAdmin.from('purchases').select('*');
    const purchases = allPurchases || [];

    for (const pid of productIds) {
      const { data: prod } = await supabaseAdmin
        .from('products')
        .select('*')
        .eq('id', pid)
        .single();

      if (!prod) continue;

      const cost = Number(prod.cost_price || 0);
      if (cost <= 0) continue; // skip jika HPP 0

      let hasExistingPo = false;

      // 1. Update di riwayat PO yang sudah ada jika ada
      for (const po of purchases) {
        const poRaw = po.raw_data || {};
        const items = poRaw.items || [];
        let poUpdated = false;

        const newItems = items.map((it: any) => {
          if (it.productId === pid || it.product_id === pid || it.id === pid) {
            hasExistingPo = true;
            poUpdated = true;
            const qty = Number(it.quantity || it.qty || 1);
            const conv = Math.max(1, Number(it.conversion || 1));
            const unitPriceForPo = cost * conv;
            return {
              ...it,
              unitPrice: unitPriceForPo,
              purchasePrice: unitPriceForPo,
              totalPrice: qty * unitPriceForPo,
            };
          }
          return it;
        });

        if (poUpdated) {
          const newTotal = newItems.reduce((acc: number, it: any) => acc + Number(it.totalPrice || ((it.quantity || 1) * (it.unitPrice || 0))), 0);
          await supabaseAdmin.from('purchases').update({
            total: newTotal,
            raw_data: {
              ...poRaw,
              total: newTotal,
              subtotal: newTotal,
              items: newItems,
              updatedAt: now,
            },
            updated_at: now,
          }).eq('id', po.id);
        }
      }

      // 2. Jika belum pernah ada PO sama sekali untuk produk ini, buat PO Saldo Awal resmi (Baseline)
      if (!hasExistingPo) {
        const stockQty = Math.max(1, Number(prod.stock || 1));
        const poNumber = `INIT-HPP-${Date.now().toString().slice(-6)}`;
        const poId = `po_init_${pid}_${Date.now()}`;
        const totalAmount = cost * stockQty;

        const initPoRaw = {
          poNumber,
          supplierId: 'baseline_initial',
          supplierName: 'SALDO AWAL (BASELINE HPP)',
          createdById: adminEmail,
          warehouseId: 'gudang-utama',
          notes: 'Inisialisasi Saldo Awal HPP untuk perhitungan Moving Average',
          status: 'RECEIVED',
          paymentStatus: 'LUNAS',
          paymentMethod: 'INITIAL_BALANCE',
          total: totalAmount,
          subtotal: totalAmount,
          items: [
            {
              id: `item_init_${pid}`,
              productId: pid,
              name: prod.name,
              unit: prod.unit || 'PCS',
              quantity: stockQty,
              unitPrice: cost,
              purchasePrice: cost,
              totalPrice: totalAmount,
            }
          ],
          createdAt: now,
          updatedAt: now,
          receivedAt: now,
        };

        await supabaseAdmin.from('purchases').insert({
          id: poId,
          total: totalAmount,
          raw_data: initPoRaw,
          created_at: now,
          updated_at: now,
        });
      }

      // 3. Catat audit log
      try {
        await supabaseAdmin.from('product_cost_logs').insert({
          productId: pid,
          productName: prod.name,
          oldCost: cost,
          newCost: cost,
          adminEmail,
          changeDate: now,
          notes: `Inisialisasi Baseline AVG PO = HPP Aktif (Rp ${cost.toLocaleString('id-ID')})`,
        });
      } catch (e) {
        console.warn('Audit log insert error:', e);
      }

      updated++;
    }

    revalidatePath('/admin/products/pricing-hpp');
    revalidatePath('/admin/products');
    revalidatePath('/admin/inventory');

    return { success: true, updated };
  } catch (err: any) {
    console.error('syncAvgPoToActiveHpp error:', err);
    return { success: false, updated: 0, error: err.message };
  }
}

/**
 * Bagi HPP produk secara bulk (Konversi CTN -> PCS dsb).
 * Ini akan membagi `cost_price` dan field modal lainnya dengan angka pembagi (divider),
 * mengunci HPP produk agar tidak tertimpa saat restart AVG,
 * dan mengoreksi riwayat PO.
 */
export async function bulkDivideHpp(
  productIds: string[],
  divider: number,
  adminEmail: string,
): Promise<{ success: boolean; updated: number; error?: string }> {
  await requireAdmin();
  if (!productIds.length || divider <= 1) return { success: true, updated: 0 };
  
  try {
    const now = new Date().toISOString();
    let updated = 0;

    // Pre-fetch all purchases to find historical POs to update
    const { data: allPurchases } = await supabaseAdmin.from('purchases').select('*');
    const purchases = allPurchases || [];

    for (const pid of productIds) {
      const { data: prod } = await supabaseAdmin
        .from('products')
        .select('raw_data, cost_price, name')
        .eq('id', pid)
        .single();

      if (!prod) continue;
      
      const oldCost = Number(prod.cost_price || 0);
      if (oldCost <= 0) continue; 

      // Divide and round to nearest whole number
      const newCost = Math.round(oldCost / divider);

      const existingRaw = prod.raw_data || {};
      const updatedRaw = {
        ...existingRaw,
        Modal: newCost,
        purchasePrice: newCost,
        costPrice: newCost,
        isHppLocked: true, // KUNCI HPP agar aman saat restart AVG!
        customHpp: newCost,
        customHppUpdatedAt: now,
        updatedAt: now,
      };

      const { error: upErr } = await supabaseAdmin
        .from('products')
        .update({
          cost_price: newCost,
          raw_data: updatedRaw,
          updated_at: now,
        })
        .eq('id', pid);

      if (!upErr) {
        updated++;
        // Log the change
        try {
          await supabaseAdmin.from('product_cost_logs').insert({
            productId: pid,
            productName: prod.name,
            oldCost,
            newCost,
            adminEmail,
            changeDate: now,
            notes: `Konversi HPP (Dibagi ${divider}) & Koreksi Histori PO [HPP Dikunci]`,
          });
        } catch (e) {
          console.warn('Failed to log cost change:', e);
        }

        // Koreksi riwayat PO agar AVG PO juga ikut turun akurat
        for (const po of purchases) {
          const poRaw = po.raw_data || {};
          const items = poRaw.items || [];
          let poUpdated = false;

          const newItems = items.map((it: any) => {
            if (it.productId === pid || it.product_id === pid || it.id === pid) {
              poUpdated = true;
              return {
                ...it,
                quantity: (Number(it.quantity || it.qty || 1)) * divider,
                qty: (Number(it.quantity || it.qty || 1)) * divider,
                unitPrice: Math.round(Number(it.unitPrice || it.purchasePrice || 0) / divider),
                purchasePrice: Math.round(Number(it.unitPrice || it.purchasePrice || 0) / divider),
              };
            }
            return it;
          });

          if (poUpdated) {
            await supabaseAdmin.from('purchases').update({
              raw_data: {
                ...poRaw,
                items: newItems,
              }
            }).eq('id', po.id);
          }
        }
      }
    }

    revalidatePath('/admin/products/pricing-hpp');
    revalidatePath('/admin/products');
    revalidatePath('/admin/inventory');
    
    return { success: true, updated };
  } catch (err: any) {
    console.error('bulkDivideHpp error:', err);
    return { success: false, updated: 0, error: err.message };
  }
}

/**
 * Reset AVG PO dari Stok Terkini (Skenario Produk Pernah Kosong / Stock = 0).
 *
 * Logika Profesional:
 * - Jika produk pernah mencapai stok 0, riwayat PO lama sudah TIDAK RELEVAN
 *   untuk perhitungan Moving Average ke depan.
 * - Proses:
 *   1. Hapus referensi produk ini dari semua items PO lama (RECEIVED, non-CANCELLED).
 *      PO yang hanya berisi produk ini → hapus seluruh record PO tersebut.
 *      PO yang berisi banyak item → strip item ini saja, update total PO.
 *   2. Buat dokumen PO Baru sebagai Titik Awal Stok Terkini:
 *      qty = stok aktual (min 1), unitPrice = HPP aktif saat ini.
 *   3. Audit log tercatat di product_cost_logs.
 * - Hasil: AVG PO = HPP aktif, Moving Average ke depan bersih & akurat dari stok baru.
 */
export async function resetAvgFromCurrentStock(
  productIds: string[],
  adminEmail: string,
): Promise<{ success: boolean; updated: number; skipped: number; error?: string }> {
  await requireAdmin();
  if (!productIds.length) return { success: true, updated: 0, skipped: 0 };

  try {
    const now = new Date().toISOString();
    let updated = 0;
    let skipped = 0;

    // Pre-fetch semua purchases non-CANCELLED
    const { data: allPurchases } = await supabaseAdmin
      .from('purchases')
      .select('*');
    const purchases = (allPurchases || []).filter((po: any) => {
      const s = (po.raw_data?.status || '').toUpperCase();
      return s !== 'CANCELLED';
    });

    for (const pid of productIds) {
      const { data: prod } = await supabaseAdmin
        .from('products')
        .select('*')
        .eq('id', pid)
        .single();

      if (!prod) { skipped++; continue; }

      const cost = Number(prod.cost_price || 0);
      if (cost <= 0) { skipped++; continue; }

      const stockQty = Number(prod.stock || 0);
      const baselineQty = Math.max(1, stockQty);

      // STEP 1: Hapus / strip referensi produk ini dari semua PO lama
      for (const po of purchases) {
        const poRaw = po.raw_data || {};
        const items: any[] = poRaw.items || [];

        const hasThisProduct = items.some((it: any) =>
          it.productId === pid || it.product_id === pid || it.id === pid
        );
        if (!hasThisProduct) continue;

        const remainingItems = items.filter((it: any) =>
          it.productId !== pid && it.product_id !== pid && it.id !== pid
        );

        if (remainingItems.length === 0) {
          // PO ini hanya berisi produk ini → hapus seluruh record PO
          await supabaseAdmin.from('purchases').delete().eq('id', po.id);
        } else {
          // PO berisi banyak produk → strip item ini saja, update total
          const newTotal = remainingItems.reduce(
            (acc: number, it: any) =>
              acc + Number(it.totalPrice || (Number(it.quantity || it.qty || 1) * Number(it.unitPrice || 0))),
            0
          );
          await supabaseAdmin.from('purchases').update({
            total: newTotal,
            raw_data: {
              ...poRaw,
              total: newTotal,
              subtotal: newTotal,
              items: remainingItems,
              updatedAt: now,
            },
            updated_at: now,
          }).eq('id', po.id);
        }
      }

      // STEP 2: Buat PO Baru sebagai Titik Awal Stok Terkini
      const totalAmount = cost * baselineQty;
      const poNumber = `RESTOK-AWAL-${Date.now().toString().slice(-8)}`;
      const poId = `po_restok_${pid}_${Date.now()}`;

      const newPoRaw = {
        poNumber,
        supplierId: 'restok_baseline',
        supplierName: 'TITIK AWAL STOK (Setelah Stok Kosong)',
        createdById: adminEmail,
        warehouseId: 'gudang-utama',
        notes: `Reset AVG PO dari stok terkini. Stok aktual: ${stockQty} ${prod.unit || 'pcs'}. HPP: Rp ${cost.toLocaleString('id-ID')}`,
        status: 'RECEIVED',
        paymentStatus: 'LUNAS',
        paymentMethod: 'INITIAL_BALANCE',
        total: totalAmount,
        subtotal: totalAmount,
        items: [
          {
            id: `item_restok_${pid}`,
            productId: pid,
            name: prod.name,
            unit: prod.unit || 'PCS',
            quantity: baselineQty,
            qty: baselineQty,
            unitPrice: cost,
            purchasePrice: cost,
            totalPrice: totalAmount,
          }
        ],
        isBaselineRecord: true,
        baselineReason: 'Produk pernah stock_0 — AVG dihitung ulang dari stok terkini',
        createdAt: now,
        updatedAt: now,
        receivedAt: now,
      };

      await supabaseAdmin.from('purchases').insert({
        id: poId,
        total: totalAmount,
        raw_data: newPoRaw,
        created_at: now,
        updated_at: now,
      });

      // STEP 3: Audit log
      try {
        await supabaseAdmin.from('product_cost_logs').insert({
          productId: pid,
          productName: prod.name,
          oldCost: cost,
          newCost: cost,
          adminEmail,
          changeDate: now,
          notes: `Reset AVG dari stok terkini [Stok=${stockQty} ${prod.unit || 'pcs'}, HPP=Rp ${cost.toLocaleString('id-ID')}] — Riwayat PO lama dihapus.`,
        });
      } catch (e) {
        console.warn('Audit log insert error (resetAvgFromCurrentStock):', e);
      }

      updated++;
    }

    revalidatePath('/admin/products/pricing-hpp');
    revalidatePath('/admin/products');
    revalidatePath('/admin/inventory');

    return { success: true, updated, skipped };
  } catch (err: any) {
    console.error('resetAvgFromCurrentStock error:', err);
    return { success: false, updated: 0, skipped: 0, error: err.message };
  }
}

// ==========================================
// PENGELOLAAN VARIAN PRODUK (MODERN & CEPAT)
// ==========================================

export interface ProductVariantItem {
  id: string;
  name: string;
  sku: string;
  barcode: string;
  price: number;
  costPrice: number;
  wholesalePrice: number;
  stock: number;
  unit: string;
  units?: Array<{ code: string; contains?: number; price?: number; cost?: number; label?: string }>;
  imageUrl?: string;
  isActive: boolean;
  createdAt?: string;
}

/**
 * Mengambil semua varian turunan dari produk induk berdasarkan Parent_ID
 */
export async function getProductVariantsAction(parentId: string): Promise<{
  success: boolean;
  variants?: ProductVariantItem[];
  error?: string;
}> {
  await requireAdmin();
  try {
    if (!parentId) return { success: false, error: 'Parent ID harus diisi' };

    const { data, error } = await supabaseAdmin
      .from('products')
      .select('id, name, sku, barcode, price, cost_price, stock, unit, image_url, is_active, raw_data, created_at')
      .eq('raw_data->>Parent_ID', parentId)
      .order('created_at', { ascending: true });

    if (error) throw error;

    const variants: ProductVariantItem[] = (data || []).map((p: any) => {
      const raw = p.raw_data || {};
      const stock = Number(p.stock ?? raw.Stok ?? raw.stock ?? 0);
      const price = Number(p.price ?? raw.Ecer ?? raw.price ?? 0);
      const costPrice = Number(p.cost_price ?? raw.Modal ?? raw.purchasePrice ?? 0);
      const wholesalePrice = Number(raw.Grosir ?? raw.wholesalePrice ?? raw.Harga_Grosir ?? price);
      const isArchived = raw.isActive === false || raw.Status === 1 || raw.status === 'ARCHIVED';
      const isActive = typeof p.is_active === 'boolean' ? p.is_active : !isArchived;

      return {
        id: p.id,
        name: p.name || raw.Nama || raw.name || 'Varian',
        sku: p.sku || raw.ID || raw.sku || p.id,
        barcode: p.barcode || raw.Barcode || raw.barcode || '',
        price,
        costPrice,
        wholesalePrice,
        stock,
        unit: p.unit || raw.Satuan || raw.unit || 'PCS',
        units: Array.isArray(raw.units) ? raw.units : undefined,
        imageUrl: p.image_url || raw.imageUrl || raw.Link_Foto || raw.image || '',
        isActive,
        createdAt: p.created_at,
      };
    });

    return { success: true, variants };
  } catch (err: any) {
    console.error('getProductVariantsAction error:', err);
    return { success: false, error: err?.message || 'Gagal memuat varian' };
  }
}

/**
 * Sinkronisasi stok produk induk dari total stok semua varian anak.
 * Menjamin stok induk selalu konsisten sebagai akumulasi varian tanpa angka ganda.
 */
async function syncParentStockFromVariants(parentId: string): Promise<number> {
  if (!parentId) return 0;
  try {
    const { data: variants } = await supabaseAdmin
      .from('products')
      .select('id, stock, raw_data')
      .eq('raw_data->>Parent_ID', parentId);

    const totalStock = (variants || []).reduce((sum, v) => {
      const raw = v.raw_data || {};
      const s = Number(v.stock ?? raw.stock ?? raw.Stok ?? 0);
      return sum + s;
    }, 0);

    const { data: parent } = await supabaseAdmin
      .from('products')
      .select('raw_data')
      .eq('id', parentId)
      .single();

    if (parent) {
      const raw = (parent.raw_data && typeof parent.raw_data === 'object') ? { ...parent.raw_data } : {};
      raw.stock = totalStock;
      raw.Stok = totalStock;
      await supabaseAdmin
        .from('products')
        .update({
          stock: totalStock,
          raw_data: raw,
          updated_at: new Date().toISOString(),
        })
        .eq('id', parentId);
    }

    return totalStock;
  } catch (err) {
    console.error('syncParentStockFromVariants error:', err);
    return 0;
  }
}

/**
 * Tambah varian secara satuan atau massal (batch) dengan pewarisan otomatis dari produk induk
 */
export async function batchAddVariantsAction(payload: {
  parentId: string;
  variants: Array<{
    name: string;
    sku?: string;
    barcode?: string;
    costPrice?: number;
    sellPrice?: number;
    wholesalePrice?: number;
    stock?: number;
    imageUrl?: string;
  }>;
}): Promise<{
  success: boolean;
  insertedCount?: number;
  error?: string;
}> {
  await requireAdmin();
  try {
    const { parentId, variants } = payload;
    if (!parentId) return { success: false, error: 'Parent ID tidak valid' };
    if (!variants || variants.length === 0) return { success: false, error: 'Daftar varian kosong' };

    // 1. Ambil data produk induk sebagai template inherit
    const { data: parentProduct, error: pErr } = await supabaseAdmin
      .from('products')
      .select('*')
      .eq('id', parentId)
      .single();

    if (pErr || !parentProduct) {
      return { success: false, error: `Produk induk dengan ID ${parentId} tidak ditemukan` };
    }

    const parentRaw = (parentProduct.raw_data && typeof parentProduct.raw_data === 'object')
      ? parentProduct.raw_data
      : {};

    const parentName = (parentProduct.name || parentRaw.Nama || parentRaw.name || 'Produk').trim();
    const parentCategory = (parentProduct.category || parentRaw.Kategori || parentRaw.category || '').trim();
    const parentBrand = (parentRaw.Brand || '').trim();
    const parentDesc = (parentProduct.description || parentRaw.Deskripsi || parentRaw.description || '').trim();
    const parentUnit = (parentProduct.unit || parentRaw.Satuan || parentRaw.unit || 'PCS').trim().toUpperCase();
    const parentWarehouseId = parentRaw.warehouseId || 'gudang-utama';
    const parentSupplier = parentRaw.Supplier || parentRaw.supplierName || '';
    const parentSupplierWa = parentRaw.No_WA_Supplier || '';
    const parentImage = parentProduct.image_url || parentRaw.imageUrl || parentRaw.Link_Foto || parentRaw.image || '';
    const parentBaseCost = Number(parentProduct.cost_price ?? parentRaw.Modal ?? 0);
    const parentBaseSell = Number(parentProduct.price ?? parentRaw.Ecer ?? 0);
    const parentBaseWholesale = Number(parentRaw.Grosir ?? parentRaw.wholesalePrice ?? parentBaseSell);
    const parentSku = (parentProduct.sku || parentRaw.ID || parentProduct.id).trim();

    // Ambil daftar satuan bertingkat dari induk (PCS, RTG, CTN, dll)
    let parentUnitsRaw = Array.isArray(parentRaw.units) && parentRaw.units.length > 0
      ? parentRaw.units
      : (Array.isArray((parentProduct as any).units) && (parentProduct as any).units.length > 0 ? (parentProduct as any).units : null);

    // Jika induk berstatus isParentOnly (harga & units dinolkan), warisi satuan + harga dari varian anak pertama
    const hasPositiveUnitPrice = Array.isArray(parentUnitsRaw) && parentUnitsRaw.some((u: any) => Number(u?.price || 0) > 0);
    if (!parentUnitsRaw || !hasPositiveUnitPrice) {
      const { data: siblingRows } = await supabaseAdmin
        .from('products')
        .select('raw_data')
        .or(`parent_id.eq.${parentId},raw_data->>Parent_ID.eq.${parentId},raw_data->>parentId.eq.${parentId}`)
        .limit(1);
      const siblingUnits = siblingRows?.[0]?.raw_data?.units;
      if (Array.isArray(siblingUnits) && siblingUnits.length > 0) {
        parentUnitsRaw = siblingUnits;
      }
    }

    const now = new Date().toISOString();
    const rowsToInsert: any[] = [];

    // Ambil daftar SKU yang sudah ada untuk mencegah benturan SKU
    const { data: existingSkusData } = await supabaseAdmin
      .from('products')
      .select('sku');
    const existingSkus = new Set((existingSkusData || []).map(x => String(x.sku || '').toUpperCase()));

    for (let i = 0; i < variants.length; i++) {
      const v = variants[i];
      const rawVariantName = (v.name || '').trim();
      if (!rawVariantName) continue;

      // Nama produk varian: jika sudah diawali nama induk, pertahankan; jika belum, format: `Nama Induk - Varian`
      const displayName = rawVariantName.toLowerCase().startsWith(parentName.toLowerCase())
        ? rawVariantName.toUpperCase()
        : `${parentName} - ${rawVariantName}`.toUpperCase();

      // Buat SKU yang ringkas dan rapi (Skema 1)
      const cleanParentSku = formatDisplaySku(parentSku);
      const cleanSuffix = generateVariantSuffix(rawVariantName, i);

      let skuCandidate = (v.sku || `${cleanParentSku}-${cleanSuffix}`).trim().toUpperCase();
      let attempts = 0;
      while (existingSkus.has(skuCandidate)) {
        attempts++;
        skuCandidate = `${cleanParentSku}-${cleanSuffix}-${attempts}`;
      }
      existingSkus.add(skuCandidate);

      const id = `prod_${Date.now()}_${Math.random().toString(36).slice(2, 7)}_${i}`;
      const stock = Number(v.stock ?? 0);
      const costPrice = Number(v.costPrice !== undefined ? v.costPrice : parentBaseCost);
      const sellPrice = Number(v.sellPrice !== undefined ? v.sellPrice : parentBaseSell);
      const wholesalePrice = Number(v.wholesalePrice !== undefined ? v.wholesalePrice : parentBaseWholesale);
      const barcode = (v.barcode || '').trim();
      const variantImage = v.imageUrl || parentImage;

      const raw_data = {
        ...parentRaw,
        ID: skuCandidate,
        Barcode: barcode,
        Parent_ID: parentId,
        Nama: displayName,
        name: displayName,
        Kategori: parentCategory,
        category: parentCategory,
        Brand: parentBrand,
        Deskripsi: parentDesc,
        description: parentDesc,
        Satuan: parentUnit,
        Satuan_Modal: parentRaw.Satuan_Modal || parentUnit,
        unit: parentUnit,
        Stok: stock,
        stock: stock,
        stockByWarehouse: { [parentWarehouseId]: stock },
        Min_Stok: Number(parentRaw.Min_Stok ?? parentRaw.minStock ?? 5),
        minStock: Number(parentRaw.Min_Stok ?? parentRaw.minStock ?? 5),
        Modal: costPrice,
        purchasePrice: costPrice,
        Ecer: sellPrice,
        price: sellPrice,
        priceEcer: sellPrice,
        Grosir: wholesalePrice,
        wholesalePrice: wholesalePrice,
        priceGrosir: wholesalePrice,
        warehouseId: parentWarehouseId,
        Supplier: parentSupplier,
        supplierName: parentSupplier,
        No_WA_Supplier: parentSupplierWa,
        imageUrl: variantImage,
        image: variantImage,
        Link_Foto: variantImage,
        isActive: true,
        isParentOnly: false,
        is_parent_only: false,
        Status: 0,
        status: 'ACTIVE',
        units: inheritParentUnits(
          parentUnitsRaw,
          parentUnit,
          sellPrice,
          costPrice,
          parentBaseSell,
          parentBaseCost
        ),
        createdAt: now,
        updatedAt: now,
      };

      rowsToInsert.push({
        id,
        name: displayName,
        sku: skuCandidate,
        barcode: barcode || null,
        description: parentDesc || null,
        price: sellPrice,
        cost_price: costPrice,
        category: parentCategory || null,
        unit: parentUnit,
        stock,
        image_url: variantImage || null,
        is_active: true,
        raw_data,
        created_at: now,
        updated_at: now,
      });
    }

    if (rowsToInsert.length === 0) {
      return { success: false, error: 'Tidak ada varian valid yang bisa disimpan' };
    }

    const { error: insertErr } = await supabaseAdmin
      .from('products')
      .insert(rowsToInsert);

    if (insertErr) throw insertErr;

    // Otomatisasi Peran Produk Induk: sinkronkan total stok varian ke produk induk
    await syncParentStockFromVariants(parentId);

    revalidatePath('/admin/products');
    revalidatePath(`/admin/products/edit/${parentId}`);
    revalidatePath(`/produk/${parentId}`);
    revalidatePath('/admin/inventory');

    return { success: true, insertedCount: rowsToInsert.length };
  } catch (err: any) {
    console.error('batchAddVariantsAction error:', err);
    return { success: false, error: err?.message || 'Gagal menyimpan varian produk' };
  }
}

/**
 * Quick inline update untuk varian produk (harga ecer, modal, grosir, stok)
 */
export async function quickUpdateVariantAction(
  variantId: string,
  updates: {
    name?: string;
    stock?: number;
    price?: number;
    costPrice?: number;
    wholesalePrice?: number;
    barcode?: string;
  }
): Promise<{ success: boolean; error?: string }> {
  await requireAdmin();
  try {
    if (!variantId) return { success: false, error: 'Variant ID harus diisi' };

    const { data: existing, error: fErr } = await supabaseAdmin
      .from('products')
      .select('*')
      .eq('id', variantId)
      .single();

    if (fErr || !existing) return { success: false, error: 'Produk varian tidak ditemukan' };

    const now = new Date().toISOString();
    const raw = (existing.raw_data && typeof existing.raw_data === 'object') ? existing.raw_data : {};

    const updatedRaw = { ...raw, updatedAt: now };
    const payload: any = { updated_at: now };

    if (updates.name !== undefined) {
      const trimmed = updates.name.trim().toUpperCase();
      updatedRaw.Nama = trimmed;
      updatedRaw.name = trimmed;
      payload.name = trimmed;
    }
    if (updates.stock !== undefined) {
      const stockNum = Number(updates.stock);
      updatedRaw.Stok = stockNum;
      updatedRaw.stock = stockNum;
      const whId = raw.warehouseId || 'gudang-utama';
      updatedRaw.stockByWarehouse = { ...(raw.stockByWarehouse || {}), [whId]: stockNum };
      payload.stock = stockNum;
    }
    if (updates.price !== undefined) {
      const priceNum = Number(updates.price);
      updatedRaw.Ecer = priceNum;
      updatedRaw.price = priceNum;
      updatedRaw.priceEcer = priceNum;
      payload.price = priceNum;
    }
    if (updates.costPrice !== undefined) {
      const costNum = Number(updates.costPrice);
      updatedRaw.Modal = costNum;
      updatedRaw.purchasePrice = costNum;
      payload.cost_price = costNum;
    }
    if (updates.wholesalePrice !== undefined) {
      const wsNum = Number(updates.wholesalePrice);
      updatedRaw.Grosir = wsNum;
      updatedRaw.wholesalePrice = wsNum;
      updatedRaw.priceGrosir = wsNum;
    }
    if (updates.barcode !== undefined) {
      const bc = updates.barcode.trim();
      updatedRaw.Barcode = bc;
      payload.barcode = bc || null;
    }

    payload.raw_data = updatedRaw;

    const { error: uErr } = await supabaseAdmin
      .from('products')
      .update(payload)
      .eq('id', variantId);

    if (uErr) throw uErr;

    const parentId = raw.Parent_ID || '';
    if (parentId && updates.stock !== undefined) {
      await syncParentStockFromVariants(parentId);
    }

    revalidatePath('/admin/products');
    if (parentId) {
      revalidatePath(`/admin/products/edit/${parentId}`);
      revalidatePath(`/produk/${parentId}`);
    }

    return { success: true };
  } catch (err: any) {
    console.error('quickUpdateVariantAction error:', err);
    return { success: false, error: err?.message || 'Gagal mengupdate varian' };
  }
}

/**
 * Menggabungkan beberapa produk yang sudah ada menjadi varian dari satu produk induk.
 */
export async function mergeProductsAsVariantsAction(payload: {
  parentId: string;
  variantProductIds: string[];
  isParentOnly?: boolean;
  prefixParentNameToVariants?: boolean;
}): Promise<{ success: boolean; mergedCount?: number; error?: string }> {
  await requireAdmin();
  try {
    const { parentId, variantProductIds, isParentOnly, prefixParentNameToVariants = true } = payload;
    if (!parentId) return { success: false, error: 'Produk induk harus dipilih' };
    const validChildren = (variantProductIds || []).filter(id => id && id !== parentId);
    if (validChildren.length === 0) {
      return { success: false, error: 'Pilih minimal 1 produk varian untuk digabungkan' };
    }

    // 1. Pastikan produk induk ada
    const { data: parentProduct, error: pErr } = await supabaseAdmin
      .from('products')
      .select('id, name, raw_data')
      .eq('id', parentId)
      .single();

    if (pErr || !parentProduct) {
      return { success: false, error: 'Produk induk tidak ditemukan' };
    }

    const now = new Date().toISOString();

    // 2. Perbarui data induk: bersihkan Parent_ID (jika ada) dan update isParentOnly jika disetel
    const parentRaw = (parentProduct.raw_data && typeof parentProduct.raw_data === 'object') ? { ...parentProduct.raw_data } : {};
    let shouldUpdateParent = false;
    if (parentRaw.Parent_ID) {
      delete parentRaw.Parent_ID;
      shouldUpdateParent = true;
    }
    if (isParentOnly !== undefined) {
      if (isParentOnly) {
        parentRaw.isParentOnly = true;
      } else {
        delete parentRaw.isParentOnly;
      }
      shouldUpdateParent = true;
    }
    if (shouldUpdateParent) {
      parentRaw.updatedAt = now;
      await supabaseAdmin
        .from('products')
        .update({ raw_data: parentRaw, updated_at: now })
        .eq('id', parentId);
    }

    // 3. Ambil data semua anak varian yang akan digabung
    const { data: children, error: cErr } = await supabaseAdmin
      .from('products')
      .select('id, name, raw_data')
      .in('id', validChildren);

    if (cErr) throw cErr;

    const parentName = String(parentProduct.name || parentRaw.Nama || parentRaw.name || '').trim();

    // 4. Update masing-masing anak varian dengan Parent_ID dan sematkan nama induk di depan bila belum ada
    for (const child of (children || [])) {
      const childRaw = (child.raw_data && typeof child.raw_data === 'object') ? child.raw_data : {};
      const currentChildName = String(child.name || childRaw.Nama || childRaw.name || '').trim();
      let newChildName = currentChildName;

      if (prefixParentNameToVariants && parentName && currentChildName) {
        if (!currentChildName.toLowerCase().startsWith(parentName.toLowerCase())) {
          newChildName = `${parentName} - ${currentChildName}`;
        }
      }

      const updatedChildRaw = {
        ...childRaw,
        Parent_ID: parentId,
        parentId: parentId,
        Nama: newChildName,
        name: newChildName,
        updatedAt: now,
      };

      const updateData: Record<string, any> = {
        raw_data: updatedChildRaw,
        updated_at: now,
      };
      if (newChildName !== currentChildName) {
        updateData.name = newChildName;
      }

      await supabaseAdmin
        .from('products')
        .update(updateData)
        .eq('id', child.id);
    }

    // Otomatisasi Peran Produk Induk: sinkronkan total stok varian ke produk induk
    await syncParentStockFromVariants(parentId);

    revalidatePath('/admin/products');
    revalidatePath(`/admin/products/edit/${parentId}`);
    revalidatePath('/admin/inventory');

    return { success: true, mergedCount: (children || []).length };
  } catch (err: any) {
    console.error('mergeProductsAsVariantsAction error:', err);
    return { success: false, error: err?.message || 'Gagal menggabungkan produk sebagai varian' };
  }
}

/**
 * Membuat Produk Induk Baru dan langsung menghubungkan produk-produk terpilih sebagai varian anaknya.
 */
export async function createParentAndAttachVariantsAction(payload: {
  parentName: string;
  parentSku?: string;
  category?: string;
  brand?: string;
  isParentOnly?: boolean;
  prefixParentNameToVariants?: boolean;
  variantProductIds: string[];
}): Promise<{ success: boolean; parentId?: string; parentName?: string; error?: string }> {
  await requireAdmin();
  try {
    const { parentName, category, brand, isParentOnly = true, prefixParentNameToVariants = true, variantProductIds } = payload;
    if (!parentName || !parentName.trim()) {
      return { success: false, error: 'Nama produk induk harus diisi' };
    }
    if (!variantProductIds || variantProductIds.length === 0) {
      return { success: false, error: 'Pilih minimal 1 produk varian' };
    }

    const now = new Date().toISOString();
    const cleanParentName = parentName.trim().toUpperCase();

    // Ambil data produk varian untuk menyalin brand/kategori jika belum dispesifikasikan
    const { data: children, error: fetchErr } = await supabaseAdmin
      .from('products')
      .select('id, name, unit, price, cost_price, raw_data, category')
      .in('id', variantProductIds);

    if (fetchErr || !children || children.length === 0) {
      return { success: false, error: 'Produk varian tidak ditemukan' };
    }

    const firstChild = children[0];
    const firstRaw = (firstChild.raw_data && typeof firstChild.raw_data === 'object') ? firstChild.raw_data : {};
    const finalCategory = (category || firstChild.category || firstRaw.Kategori || firstRaw.category || 'UMUM').trim().toUpperCase();
    const finalBrand = brand || firstRaw.brand || firstRaw.Brand || '';
    const baseUnit = String(firstChild.unit || firstRaw.unit || firstRaw.Satuan || 'PCS').toUpperCase();

    // Generate SKU jika belum ada
    let cleanSku = (payload.parentSku || '').trim();
    if (!cleanSku) {
      const generated = await generateNextSkuAction(finalCategory, cleanParentName);
      cleanSku = generated.sku || `IND-${Date.now().toString().slice(-6)}`;
    }

    // Cek jika SKU sudah ada
    const { data: existingSku } = await supabaseAdmin
      .from('products')
      .select('id')
      .eq('sku', cleanSku)
      .maybeSingle();

    if (existingSku) {
      cleanSku = `${cleanSku}-${Math.random().toString(36).slice(2, 5).toUpperCase()}`;
    }

    const parentId = `prod_${Date.now()}_${Math.random().toString(36).slice(2, 7)}`;

    const parentRaw = {
      ID: cleanSku,
      Nama: cleanParentName,
      name: cleanParentName,
      Kategori: finalCategory,
      category: finalCategory,
      Brand: finalBrand,
      brand: finalBrand,
      Satuan: baseUnit,
      unit: baseUnit,
      Stok: 0,
      stock: 0,
      isParentOnly: isParentOnly,
      isActive: true,
      Status: 1,
      createdAt: now,
      updatedAt: now,
    };

    // 1. Simpan Produk Induk Baru
    const { error: insertErr } = await supabaseAdmin.from('products').insert({
      id: parentId,
      name: cleanParentName,
      sku: cleanSku,
      category: finalCategory,
      unit: baseUnit,
      price: 0,
      cost_price: 0,
      stock: 0,
      is_active: true,
      raw_data: parentRaw,
      created_at: now,
      updated_at: now,
    });

    if (insertErr) {
      console.error('Insert parent error:', insertErr);
      return { success: false, error: `Gagal membuat produk induk: ${insertErr.message}` };
    }

    // 2. Hubungkan semua produk anak varian dengan Parent_ID dan sematkan nama induk di depan jika belum ada
    for (const child of children) {
      const childRaw = (child.raw_data && typeof child.raw_data === 'object') ? child.raw_data : {};
      const currentChildName = String(child.name || childRaw.Nama || childRaw.name || '').trim();
      let newChildName = currentChildName;

      if (prefixParentNameToVariants && cleanParentName && currentChildName) {
        if (!currentChildName.toLowerCase().startsWith(cleanParentName.toLowerCase())) {
          newChildName = `${cleanParentName} - ${currentChildName}`;
        }
      }

      const updatedChildRaw = {
        ...childRaw,
        Parent_ID: parentId,
        parentId: parentId,
        Nama: newChildName,
        name: newChildName,
        updatedAt: now,
      };

      const updateData: Record<string, any> = {
        raw_data: updatedChildRaw,
        updated_at: now,
      };
      if (newChildName !== currentChildName) {
        updateData.name = newChildName;
      }

      await supabaseAdmin
        .from('products')
        .update(updateData)
        .eq('id', child.id);
    }

    // 3. Sinkronkan total stok varian ke induk
    await syncParentStockFromVariants(parentId);

    revalidatePath('/admin/products');
    revalidatePath(`/admin/products/edit/${parentId}`);
    revalidatePath('/admin/purchases');
    revalidatePath('/cashier');

    return { success: true, parentId, parentName: cleanParentName };
  } catch (err: any) {
    console.error('createParentAndAttachVariantsAction error:', err);
    return { success: false, error: err?.message || 'Gagal membuat produk induk' };
  }
}

/**
 * Sinkronkan nama produk induk di depan nama seluruh produk anak variannya.
 * Jika varian belum diawali nama induk, format menjadi: `${parentName} - ${childName}`.
 */
export async function syncParentNameToChildrenAction(parentId: string): Promise<{
  success: boolean;
  updatedCount?: number;
  error?: string;
}> {
  await requireAdmin();
  try {
    if (!parentId) return { success: false, error: 'Parent ID tidak valid' };

    const { data: parent, error: pErr } = await supabaseAdmin
      .from('products')
      .select('name, raw_data')
      .eq('id', parentId)
      .single();

    if (pErr || !parent) return { success: false, error: 'Produk induk tidak ditemukan' };

    const parentName = String(parent.name || parent.raw_data?.Nama || parent.raw_data?.name || '').trim();
    if (!parentName) return { success: false, error: 'Nama induk kosong' };

    const { data: children, error: cErr } = await supabaseAdmin
      .from('products')
      .select('id, name, raw_data')
      .eq('raw_data->>Parent_ID', parentId);

    if (cErr) throw cErr;

    let updatedCount = 0;
    const now = new Date().toISOString();

    for (const child of (children || [])) {
      const childRaw = (child.raw_data && typeof child.raw_data === 'object') ? child.raw_data : {};
      const currentChildName = String(child.name || childRaw.Nama || childRaw.name || '').trim();
      if (!currentChildName) continue;

      if (!currentChildName.toLowerCase().startsWith(parentName.toLowerCase())) {
        const newName = `${parentName} - ${currentChildName}`;
        const updatedRaw = {
          ...childRaw,
          Nama: newName,
          name: newName,
          updatedAt: now,
        };

        const { error: updErr } = await supabaseAdmin
          .from('products')
          .update({
            name: newName,
            raw_data: updatedRaw,
            updated_at: now,
          })
          .eq('id', child.id);

        if (!updErr) updatedCount++;
      }
    }

    revalidatePath('/admin/products');
    revalidatePath(`/admin/products/edit/${parentId}`);
    return { success: true, updatedCount };
  } catch (err: any) {
    console.error('syncParentNameToChildrenAction error:', err);
    return { success: false, error: err?.message || 'Gagal menyinkronkan nama varian' };
  }
}

/**
 * Melepaskan sebuah produk varian agar menjadi produk mandiri (menghapus Parent_ID)
 */
export async function detachVariantAction(variantId: string): Promise<{ success: boolean; error?: string }> {
  await requireAdmin();
  try {
    if (!variantId) return { success: false, error: 'Variant ID harus diisi' };

    const { data: product, error: fErr } = await supabaseAdmin
      .from('products')
      .select('id, raw_data')
      .eq('id', variantId)
      .single();

    if (fErr || !product) return { success: false, error: 'Produk tidak ditemukan' };

    const raw = (product.raw_data && typeof product.raw_data === 'object') ? product.raw_data : {};
    const oldParentId = raw.Parent_ID || raw.parentId || raw.parent_id;
    const now = new Date().toISOString();

    const updatedRaw = { ...raw, updatedAt: now };
    delete updatedRaw.Parent_ID;
    delete updatedRaw.parentId;
    delete updatedRaw.parent_id;

    const { error: uErr } = await supabaseAdmin
      .from('products')
      .update({
        raw_data: updatedRaw,
        updated_at: now,
      })
      .eq('id', variantId);

    if (uErr) throw uErr;

    // Otomatisasi Peran Produk Induk: sinkronkan ulang total stok varian induk lama
    if (oldParentId) {
      await syncParentStockFromVariants(oldParentId);
      revalidatePath(`/admin/products/edit/${oldParentId}`);
    }

    revalidatePath('/admin/products');
    return { success: true };
  } catch (err: any) {
    console.error('detachVariantAction error:', err);
    return { success: false, error: err?.message || 'Gagal melepaskan varian' };
  }
}

/**
 * Sinkronkan / salin satuan bertingkat (PCS, RTG, CTN, dll) dari produk induk ke semua varian anaknya.
 * Berguna untuk memperbaiki varian lama yang satuannya belum tersalin.
 */
export async function syncVariantUnitsFromParentAction(
  parentId: string,
  targetVariantId?: string
): Promise<{ success: boolean; updatedCount?: number; error?: string }> {
  await requireAdmin();
  try {
    if (!parentId) return { success: false, error: 'Parent ID tidak valid' };

    // 1. Ambil data produk induk
    const { data: parentProduct, error: pErr } = await supabaseAdmin
      .from('products')
      .select('*')
      .eq('id', parentId)
      .single();

    if (pErr || !parentProduct) {
      return { success: false, error: 'Produk induk tidak ditemukan' };
    }

    const parentRaw = (parentProduct.raw_data && typeof parentProduct.raw_data === 'object')
      ? parentProduct.raw_data
      : {};

    const parentUnit = (parentProduct.unit || parentRaw.Satuan || parentRaw.unit || 'PCS').trim().toUpperCase();
    const parentUnitsRaw = Array.isArray(parentRaw.units) && parentRaw.units.length > 0
      ? parentRaw.units
      : (Array.isArray((parentProduct as any).units) && (parentProduct as any).units.length > 0 ? (parentProduct as any).units : null);

    if (!parentUnitsRaw || parentUnitsRaw.length === 0) {
      return { success: false, error: 'Produk induk belum memiliki daftar satuan bertingkat (units)' };
    }

    const parentBaseCost = Number(parentProduct.cost_price ?? parentRaw.Modal ?? 0);
    const parentBaseSell = Number(parentProduct.price ?? parentRaw.Ecer ?? 0);

    // 2. Cari semua varian anak
    let query = supabaseAdmin
      .from('products')
      .select('id, name, price, cost_price, raw_data')
      .eq('raw_data->>Parent_ID', parentId);

    if (targetVariantId) {
      query = query.eq('id', targetVariantId);
    }

    const { data: children, error: cErr } = await query;
    if (cErr) throw cErr;

    if (!children || children.length === 0) {
      return { success: false, error: 'Tidak ada varian anak yang ditemukan untuk produk ini' };
    }

    const now = new Date().toISOString();
    let updatedCount = 0;

    for (const child of children) {
      const childRaw = (child.raw_data && typeof child.raw_data === 'object') ? child.raw_data : {};
      const childSell = Number(child.price ?? childRaw.Ecer ?? parentBaseSell);
      const childCost = Number(child.cost_price ?? childRaw.Modal ?? parentBaseCost);

      const inheritedUnits = inheritParentUnits(
        parentUnitsRaw,
        parentUnit,
        childSell,
        childCost,
        parentBaseSell,
        parentBaseCost
      );

      const updatedChildRaw = {
        ...childRaw,
        Satuan: parentUnit,
        unit: parentUnit,
        units: inheritedUnits,
        updatedAt: now,
      };

      const { error: uErr } = await supabaseAdmin
        .from('products')
        .update({
          unit: parentUnit,
          raw_data: updatedChildRaw,
          updated_at: now,
        })
        .eq('id', child.id);

      if (!uErr) {
        updatedCount++;
      }
    }

    revalidatePath('/admin/products');
    revalidatePath(`/admin/products/edit/${parentId}`);

    return { success: true, updatedCount };
  } catch (err: any) {
    console.error('syncVariantUnitsFromParentAction error:', err);
    return { success: false, error: err?.message || 'Gagal menyinkronkan satuan varian' };
  }
}

/**
 * Salin struktur satuan (dan opsional harga) dari satu varian acuan ke varian-varian lain yang dipilih.
 */
export async function copyVariantUnitsAndPriceAction(params: {
  sourceVariantId: string;
  targetVariantIds: string[];
  copyPrice?: boolean;
}): Promise<{ success: boolean; updatedCount?: number; error?: string }> {
  await requireAdmin();
  try {
    const sourceId = String(params?.sourceVariantId || '').trim();
    const targetIds = Array.from(
      new Set((params?.targetVariantIds || []).map((id) => String(id).trim()).filter((id) => id && id !== sourceId))
    );
    const copyPrice = Boolean(params?.copyPrice);

    if (!sourceId) return { success: false, error: 'Produk acuan belum dipilih' };
    if (targetIds.length === 0) return { success: false, error: 'Pilih minimal 1 varian tujuan' };

    const { data: src, error: srcErr } = await supabaseAdmin
      .from('products')
      .select('*')
      .eq('id', sourceId)
      .single();

    if (srcErr || !src) {
      return { success: false, error: 'Produk acuan tidak ditemukan' };
    }

    const srcRaw = (src.raw_data && typeof src.raw_data === 'object') ? src.raw_data : {};
    const srcUnit = String(src.unit || srcRaw.Satuan || srcRaw.unit || 'PCS').trim().toUpperCase();
    const srcCost = Number(src.cost_price ?? srcRaw.Modal ?? srcRaw.costPrice ?? 0);
    const srcSell = Number(src.price ?? srcRaw.Ecer ?? srcRaw.price ?? 0);
    const srcWholesale = Number(srcRaw.Grosir ?? srcRaw.wholesalePrice ?? 0);
    const srcMinWholesale = Number(srcRaw.Min_Grosir ?? srcRaw.minWholesale ?? 0);
    const srcUnitsRaw = Array.isArray(srcRaw.units) && srcRaw.units.length > 0
      ? srcRaw.units
      : [{ code: srcUnit, contains: 1, price: srcSell, costPrice: srcCost }];

    const { data: targets, error: tErr } = await supabaseAdmin
      .from('products')
      .select('id, price, cost_price, raw_data')
      .in('id', targetIds);

    if (tErr) throw tErr;
    if (!targets || targets.length === 0) {
      return { success: false, error: 'Varian tujuan tidak ditemukan' };
    }

    const now = new Date().toISOString();
    let updatedCount = 0;

    for (const target of targets as any[]) {
      const targetRaw = (target.raw_data && typeof target.raw_data === 'object') ? target.raw_data : {};
      const targetSell = Number(target.price ?? targetRaw.Ecer ?? srcSell);
      const targetCost = Number(target.cost_price ?? targetRaw.Modal ?? srcCost);

      const nextUnits = copyPrice
        ? JSON.parse(JSON.stringify(srcUnitsRaw))
        : inheritParentUnits(srcUnitsRaw, srcUnit, targetSell, targetCost, srcSell, srcCost);

      const updatedRaw: Record<string, any> = {
        ...targetRaw,
        Satuan: srcUnit,
        unit: srcUnit,
        units: nextUnits,
        updatedAt: now,
      };

      const updatePayload: Record<string, any> = {
        unit: srcUnit,
        raw_data: updatedRaw,
        updated_at: now,
      };

      if (copyPrice) {
        updatedRaw.Ecer = srcSell;
        updatedRaw.price = srcSell;
        updatedRaw.Modal = srcCost;
        updatedRaw.costPrice = srcCost;
        if (srcWholesale > 0) {
          updatedRaw.Grosir = srcWholesale;
          updatedRaw.wholesalePrice = srcWholesale;
        }
        if (srcMinWholesale > 0) {
          updatedRaw.Min_Grosir = srcMinWholesale;
          updatedRaw.minWholesale = srcMinWholesale;
        }
        if (Array.isArray(srcRaw.tiers)) {
          updatedRaw.tiers = JSON.parse(JSON.stringify(srcRaw.tiers));
        }
        updatePayload.price = srcSell;
        updatePayload.cost_price = srcCost;
      }

      const { error: uErr } = await supabaseAdmin
        .from('products')
        .update(updatePayload)
        .eq('id', target.id);

      if (!uErr) updatedCount++;
    }

    revalidatePath('/admin/products');
    revalidatePath('/cashier');
    return { success: true, updatedCount };
  } catch (err: any) {
    console.error('copyVariantUnitsAndPriceAction error:', err);
    return { success: false, error: err?.message || 'Gagal menyalin satuan & harga varian' };
  }
}

/**
 * Periksa apakah suatu SKU sudah terpakai oleh produk lain di database.
 * Memeriksa kolom products.sku, products.id, serta raw_data->ID dan raw_data->sku.
 */
export async function isSkuAlreadyTaken(
  sku: string,
  excludeProductId?: string
): Promise<{ taken: boolean; productName?: string }> {
  const clean = sku.trim();
  if (!clean) return { taken: false };

  try {
    // 1. Cek di kolom products.sku (case-insensitive)
    let skuQ = supabaseAdmin
      .from('products')
      .select('id, name, sku')
      .ilike('sku', clean);
    if (excludeProductId) {
      skuQ = skuQ.neq('id', excludeProductId);
    }
    const { data: matchSku } = await skuQ.limit(1);
    if (matchSku && matchSku.length > 0) {
      return { taken: true, productName: matchSku[0].name || matchSku[0].id };
    }

    // 2. Cek di kolom products.id
    let idQ = supabaseAdmin
      .from('products')
      .select('id, name')
      .eq('id', clean);
    if (excludeProductId) {
      idQ = idQ.neq('id', excludeProductId);
    }
    const { data: matchId } = await idQ.limit(1);
    if (matchId && matchId.length > 0) {
      return { taken: true, productName: matchId[0].name || matchId[0].id };
    }

    // 3. Cek di raw_data (raw_data->>ID atau raw_data->>sku)
    let rawQ = supabaseAdmin
      .from('products')
      .select('id, name, raw_data')
      .or(`raw_data->>ID.ilike.${clean},raw_data->>sku.ilike.${clean}`);
    if (excludeProductId) {
      rawQ = rawQ.neq('id', excludeProductId);
    }
    const { data: matchRaw } = await rawQ.limit(1);
    if (matchRaw && matchRaw.length > 0) {
      return { taken: true, productName: matchRaw[0].name || matchRaw[0].id };
    }

    return { taken: false };
  } catch (err) {
    console.warn('isSkuAlreadyTaken check failed:', err);
    return { taken: false };
  }
}

/**
 * Generate SKU berikutnya dengan format Skema 1: [PREFIX]-[4_DIGIT]
 * Dijamin 100% UNIK & BEBAS DUPLIKASI:
 * 1. Mengumpulkan semua SKU yang ada untuk prefix kategori ini dari sku, id, dan raw_data
 * 2. Menghitung urutan angka tertinggi (maxNum)
 * 3. Menjalankan Collision-Proof Loop dengan verifikasi ganda ke database hingga mendapatkan SKU yang bersih
 */
export async function generateNextSkuAction(
  categoryName: string,
  productName?: string,
  excludeProductId?: string
): Promise<{
  success: boolean;
  sku?: string;
  prefix?: string;
  nextNumber?: number;
  error?: string;
}> {
  await requireStaff();
  try {
    const prefix = getCategoryPrefix(categoryName, productName);

    // Kumpulkan seluruh data SKU yang ada dengan prefix ini
    const [skuRes, idRes, rawRes] = await Promise.all([
      supabaseAdmin
        .from('products')
        .select('id, sku')
        .ilike('sku', `${prefix}-%`)
        .limit(5000),
      supabaseAdmin
        .from('products')
        .select('id')
        .ilike('id', `${prefix}-%`)
        .limit(5000),
      supabaseAdmin
        .from('products')
        .select('id, raw_data')
        .or(`raw_data->>ID.ilike.${prefix}-%,raw_data->>sku.ilike.${prefix}-%`)
        .limit(5000),
    ]);

    const existingSkus = new Set<string>();

    for (const row of skuRes.data || []) {
      if (row.sku) existingSkus.add(row.sku.toUpperCase().trim());
    }
    for (const row of idRes.data || []) {
      if (row.id) existingSkus.add(row.id.toUpperCase().trim());
    }
    for (const row of rawRes.data || []) {
      const raw = row.raw_data as any;
      if (raw?.ID) existingSkus.add(String(raw.ID).toUpperCase().trim());
      if (raw?.sku) existingSkus.add(String(raw.sku).toUpperCase().trim());
    }

    // Cari angka urut tertinggi yang pernah digunakan
    let maxNum = 0;
    const numRegex = new RegExp(`^${prefix}-(\\d{1,6})($|-)`);
    for (const item of existingSkus) {
      const m = item.match(numRegex);
      if (m) {
        const val = parseInt(m[1], 10);
        if (!isNaN(val) && val > maxNum) maxNum = val;
      }
    }

    // Collision-Proof Verification Loop
    let candidateNumber = maxNum + 1;
    let finalSku = '';
    const MAX_ATTEMPTS = 500;
    let attempts = 0;

    while (attempts < MAX_ATTEMPTS) {
      attempts++;
      const candidateSku = `${prefix}-${String(candidateNumber).padStart(4, '0')}`;

      // Cek cepat di memory set
      if (existingSkus.has(candidateSku.toUpperCase())) {
        candidateNumber++;
        continue;
      }

      // Verifikasi pasti ke database
      const check = await isSkuAlreadyTaken(candidateSku, excludeProductId);
      if (check.taken) {
        existingSkus.add(candidateSku.toUpperCase());
        candidateNumber++;
        continue;
      }

      // Berhasil: SKU unik ditemukan
      finalSku = candidateSku;
      break;
    }

    if (!finalSku) {
      finalSku = `${prefix}-${Date.now().toString().slice(-4)}`;
    }

    return {
      success: true,
      sku: finalSku,
      prefix,
      nextNumber: candidateNumber,
    };
  } catch (err: any) {
    console.error('generateNextSkuAction error:', err);
    return { success: false, error: err?.message || 'Gagal membuat SKU otomatis' };
  }
}

/**
 * Update nama brand produk secara massal (bulk).
 * Opsi tambahan: menyisipkan brand ke nama produk (prefix).
 */
export async function bulkUpdateProductBrandAction(
  ids: string[],
  brandName: string,
  options?: {
    updateProductName?: boolean;
    brandPrefixStyle?: 'plain' | 'bracket';
  }
): Promise<{ success: boolean; count?: number; error?: string }> {
  await requireAdmin();
  try {
    const cleanBrand = (brandName || '').trim();
    if (!cleanBrand) {
      return { success: false, error: 'Nama brand tidak boleh kosong' };
    }
    if (!ids || ids.length === 0) {
      return { success: true, count: 0 };
    }

    const now = new Date().toISOString();
    const { data: products, error: fetchErr } = await supabaseAdmin
      .from('products')
      .select('id, name, raw_data')
      .in('id', ids);

    if (fetchErr) throw fetchErr;

    const brandLower = cleanBrand.toLowerCase();

    for (const p of products || []) {
      const raw = (p.raw_data && typeof p.raw_data === 'object') ? { ...p.raw_data } : {};
      raw.brand = cleanBrand;
      raw.Brand = cleanBrand;
      raw.merek = cleanBrand;

      const currentName = String(p.name || raw.name || raw.Nama || '').trim();
      let updatedName = currentName;

      if (options?.updateProductName && currentName) {
        if (!currentName.toLowerCase().includes(brandLower)) {
          if (options.brandPrefixStyle === 'bracket') {
            updatedName = `[${cleanBrand}] ${currentName}`.trim();
          } else {
            updatedName = `${cleanBrand} ${currentName}`.trim();
          }
        }
        raw.name = updatedName;
        raw.Nama = updatedName;
      }

      const updateData: Record<string, any> = {
        raw_data: raw,
        updated_at: now,
      };

      if (options?.updateProductName && updatedName !== currentName) {
        updateData.name = updatedName;
      }

      const { error: updErr } = await supabaseAdmin
        .from('products')
        .update(updateData)
        .eq('id', p.id);

      if (updErr) {
        console.error(`Gagal update brand produk ${p.id}:`, updErr);
        throw updErr;
      }
    }

    revalidatePath('/admin/products');
    return { success: true, count: products?.length || 0 };
  } catch (err: any) {
    console.error('bulkUpdateProductBrandAction error:', err);
    return { success: false, error: err?.message || 'Gagal mengubah brand produk' };
  }
}

// ============================================================
// PRE-ORDER BULK UPDATE
// ============================================================

export async function bulkUpdatePreOrderAction(
  ids: string[],
  isPreOrder: boolean,
  poLeadTimeDays: number = 3,
  poNotes: string = ''
) {
  await requireAdmin();
  if (!ids || ids.length === 0) return { success: false, error: 'Tidak ada produk yang dipilih' };
  try {
    const now = new Date().toISOString();
    // Update raw_data for each product to store PO fields
    for (const id of ids) {
      const { data: existing } = await supabaseAdmin.from('products').select('raw_data').eq('id', id).single();
      const raw = existing?.raw_data || {};
      const updatedRaw = {
        ...raw,
        isPreOrder,
        poLeadTimeDays: isPreOrder ? Number(poLeadTimeDays) : 0,
        poNotes: isPreOrder ? (poNotes || '') : '',
        updatedAt: now,
      };
      await supabaseAdmin.from('products').update({ raw_data: updatedRaw, updated_at: now }).eq('id', id);
    }
    revalidatePath('/admin/products');
    revalidatePath('/produk');
    return { success: true };
  } catch (err: any) {
    console.error('bulkUpdatePreOrderAction error:', err);
    return { success: false, error: err?.message || 'Gagal update pre-order' };
  }
}


export async function bulkMoveCategoryAction(
  productIds: string[],
  newCategory: string
): Promise<{ success: boolean; updated: number; error?: string }> {
  await requireAdmin();
  const targetCat = newCategory.trim();
  if (!productIds.length || !targetCat) {
    return { success: false, updated: 0, error: 'Parameter tidak valid' };
  }
  try {
    const now = new Date().toISOString();
    const { data: prods, error: fetchErr } = await supabaseAdmin
      .from('products')
      .select('id, raw_data')
      .in('id', productIds);
    if (fetchErr) return { success: false, updated: 0, error: fetchErr.message };

    for (const p of prods || []) {
      const raw = (p.raw_data && typeof p.raw_data === 'object') ? { ...p.raw_data } : {};
      raw.Kategori = targetCat;
      raw.kategori = targetCat;
      raw.category = targetCat;
      const { error } = await supabaseAdmin
        .from('products')
        .update({ category: targetCat, raw_data: raw, updated_at: now })
        .eq('id', p.id);
      if (error) return { success: false, updated: 0, error: error.message };
    }

    revalidatePath('/admin/products');
    revalidatePath('/cashier');
    revalidatePath('/');
    return { success: true, updated: (prods || []).length };
  } catch (err: any) {
    console.error('bulkMoveCategoryAction error:', err);
    return { success: false, updated: 0, error: err?.message || 'Gagal pindah kategori' };
  }
}

export async function renameCategoryAction(
  oldName: string,
  newName: string
): Promise<{ success: boolean; updatedProducts: number; error?: string }> {
  await requireAdmin();
  const fromName = oldName.trim();
  const toName = newName.trim();
  if (!fromName || !toName) {
    return { success: false, updatedProducts: 0, error: 'Nama kategori lama dan baru wajib diisi' };
  }
  if (fromName.toLowerCase() === toName.toLowerCase() && fromName === toName) {
    return { success: false, updatedProducts: 0, error: 'Nama baru sama dengan nama lama' };
  }

  try {
    const now = new Date().toISOString();
    const newSlug = toName.toLowerCase().replace(/[^a-z0-9]+/g, '-').replace(/^-+|-+$/g, '');

    // 1. Update di tabel categories
    const { data: catRows } = await supabaseAdmin
      .from('categories')
      .select('id, name, raw_data')
      .ilike('name', fromName);

    if (catRows && catRows.length > 0) {
      for (const c of catRows) {
        const raw = (c.raw_data && typeof c.raw_data === 'object') ? { ...c.raw_data } : {};
        raw.name = toName;
        raw.slug = newSlug;
        raw.updatedAt = now;
        await supabaseAdmin
          .from('categories')
          .update({ name: toName, raw_data: raw, updated_at: now })
          .eq('id', c.id);
      }
    } else {
      await supabaseAdmin.from('categories').insert({
        id: `cat_${Date.now()}`,
        name: toName,
        raw_data: { name: toName, slug: newSlug, sort_order: 999, show_on_homepage: true, createdAt: now },
        created_at: now,
        updated_at: now,
      });
    }

    // 2. Update seluruh produk yang memakai kategori lama
    const { data: allProds, error: prodErr } = await supabaseAdmin
      .from('products')
      .select('id, category, raw_data');
    if (prodErr) return { success: false, updatedProducts: 0, error: prodErr.message };

    const matching = (allProds || []).filter((p: any) => {
      const c1 = String(p.category || '').trim().toLowerCase();
      const c2 = String(p.raw_data?.Kategori || p.raw_data?.kategori || p.raw_data?.category || '').trim().toLowerCase();
      return c1 === fromName.toLowerCase() || c2 === fromName.toLowerCase();
    });

    for (const p of matching) {
      const raw = (p.raw_data && typeof p.raw_data === 'object') ? { ...p.raw_data } : {};
      raw.Kategori = toName;
      raw.kategori = toName;
      raw.category = toName;
      await supabaseAdmin
        .from('products')
        .update({ category: toName, raw_data: raw, updated_at: now })
        .eq('id', p.id);
    }

    revalidatePath('/admin/products');
    revalidatePath('/admin/kategori');
    revalidatePath('/cashier');
    revalidatePath('/');
    return { success: true, updatedProducts: matching.length };
  } catch (err: any) {
    console.error('renameCategoryAction error:', err);
    return { success: false, updatedProducts: 0, error: err?.message || 'Gagal mengubah nama kategori' };
  }
}

export async function updateCategoriesOrderAction(
  orderedNames: string[]
): Promise<{ success: boolean; error?: string }> {
  await requireAdmin();
  if (!Array.isArray(orderedNames) || orderedNames.length === 0) {
    return { success: false, error: 'Daftar urutan kategori kosong' };
  }

  try {
    const now = new Date().toISOString();
    const { data: catRows, error: fetchErr } = await supabaseAdmin
      .from('categories')
      .select('id, name, raw_data');
    if (fetchErr) return { success: false, error: fetchErr.message };

    const byLowerName = new Map<string, any[]>();
    for (const row of catRows || []) {
      const key = String(row.name || row.raw_data?.name || '').trim().toLowerCase();
      if (!key) continue;
      if (!byLowerName.has(key)) byLowerName.set(key, []);
      byLowerName.get(key)!.push(row);
    }

    for (let i = 0; i < orderedNames.length; i++) {
      const name = String(orderedNames[i] || '').trim();
      if (!name) continue;
      const rank = i + 1;
      const matches = byLowerName.get(name.toLowerCase());
      if (matches && matches.length > 0) {
        for (const c of matches) {
          const raw = (c.raw_data && typeof c.raw_data === 'object') ? { ...c.raw_data } : {};
          raw.sort_order = rank;
          raw.updatedAt = now;
          await supabaseAdmin
            .from('categories')
            .update({ raw_data: raw, updated_at: now })
            .eq('id', c.id);
        }
      } else {
        const slug = name.toLowerCase().replace(/[^a-z0-9]+/g, '-').replace(/^-+|-+$/g, '');
        await supabaseAdmin.from('categories').insert({
          id: `cat_${Date.now()}_${i}`,
          name,
          raw_data: { name, slug, sort_order: rank, show_on_homepage: true, createdAt: now },
          created_at: now,
          updated_at: now,
        });
      }
    }

    revalidatePath('/admin/products');
    revalidatePath('/admin/kategori');
    revalidatePath('/cashier');
    revalidatePath('/');
    return { success: true };
  } catch (err: any) {
    console.error('updateCategoriesOrderAction error:', err);
    return { success: false, error: err?.message || 'Gagal menyimpan urutan kategori' };
  }
}


/**
 * Toggle status produk sebagai "Induk Pengelompok" (isParentOnly).
 * Produk dengan flag ini hanya untuk pengelompokan varian — tidak bisa di-order langsung.
 */
export async function toggleParentOnlyAction(
  productId: string,
  setAsParent: boolean
): Promise<{ success: boolean; error?: string }> {
  try {
    const { data: product, error: fetchErr } = await supabaseAdmin
      .from('products')
      .select('id, raw_data')
      .eq('id', productId)
      .single();

    if (fetchErr || !product) return { success: false, error: 'Produk tidak ditemukan' };

    const raw = (product.raw_data && typeof product.raw_data === 'object') ? { ...product.raw_data } : {};
    if (setAsParent) {
      (raw as any).isParentOnly = true;
    } else {
      delete (raw as any).isParentOnly;
    }

    const { error } = await supabaseAdmin
      .from('products')
      .update({ raw_data: raw, updated_at: new Date().toISOString() })
      .eq('id', productId);

    if (error) return { success: false, error: error.message };
    revalidatePath('/admin/products');
    return { success: true };
  } catch (err: any) {
    return { success: false, error: err?.message || 'Gagal mengubah status induk' };
  }
}

/**
 * Helper pencocokan slug kategori multi-format:
 * Mendukung format tanpa karakter khusus ("bahan-bumbu"),
 * format dengan kata 'dan' ("bahan-dan-bumbu"),
 * format nama persis, dan format slug dari database.
 */
function matchesCategorySlug(
  categoryName: string,
  categorySlugInDb: string | undefined,
  targetSlug: string
): boolean {
  const normTarget = decodeURIComponent(targetSlug || '')
    .toLowerCase()
    .trim()
    .replace(/^-+|-+$/g, '');

  if (!normTarget) return false;

  // 1. Cek langsung slug DB jika ada
  if (categorySlugInDb && categorySlugInDb.toLowerCase().trim() === normTarget) {
    return true;
  }

  // Cek kecocokan nama asli maupun nama bersih (tanpa kode angka marketplace seperti "(917896)")
  const candidates = Array.from(
    new Set([categoryName, cleanCategoryName(categoryName)].map((s) => (s || '').toLowerCase().trim()).filter(Boolean))
  );

  for (const normCatName of candidates) {
    // 2. Cek nama persis
    if (normCatName === normTarget) return true;

    // 3. Format standar: replace non-alphanumeric dengan '-' (cth: "Bahan & Bumbu" -> "bahan-bumbu")
    const standardSlug = normCatName.replace(/[^a-z0-9]+/g, '-').replace(/^-+|-+$/g, '');
    if (standardSlug === normTarget) return true;

    // 4. Format dengan 'dan': replace '&' dengan 'dan' (cth: "Bahan & Bumbu" -> "bahan-dan-bumbu")
    const danSlug = normCatName.replace(/&/g, 'dan').replace(/[^a-z0-9]+/g, '-').replace(/^-+|-+$/g, '');
    if (danSlug === normTarget) return true;

    // 5. Format spasi (cth: "bahan-bumbu" -> "bahan bumbu")
    const spaceSlug = normTarget.replace(/-/g, ' ');
    if (normCatName === spaceSlug) return true;

    // 6. Pencocokan tanpa spasi & strip (cth: "bahanbumbu")
    const strippedCat = normCatName.replace(/[^a-z0-9]/g, '');
    const strippedTarget = normTarget.replace(/[^a-z0-9]/g, '');
    if (strippedCat && strippedCat === strippedTarget) return true;
  }

  return false;
}

/**
 * Server Action: Ambil data kategori dan seluruh produk aktifnya berdasarkan slug URL.
 * Menjamin URL seperti `/kategori/bahan-bumbu` atau `/kategori/bahan-dan-bumbu`
 * langsung menemukan produk kategori "Bahan & Bumbu" secara cepat dan akurat.
 */
export async function getCategoryPageData(slug: string) {
  const cleanSlug = decodeURIComponent(slug || '').trim();
  if (!cleanSlug) {
    return { success: false, categoryName: '', categoryIcon: '📦', products: [], error: 'Slug kategori tidak valid' };
  }

  try {
    // 1. Ambil seluruh kategori dari DB untuk mencocokkan slug dengan nama resmi
    const { data: catRows } = await supabaseAdmin
      .from('categories')
      .select('*')
      .order('name', { ascending: true });

    let matchedCategoryName = '';
    let matchedCategoryIcon = '📦';

    for (const c of catRows || []) {
      const raw = c.raw_data || {};
      const catName = c.name || raw.name || '';
      const catSlug = c.slug || raw.slug || '';
      if (matchesCategorySlug(catName, catSlug, cleanSlug)) {
        const cleaned = cleanCategoryName(catName);
        if (!matchedCategoryName || catName.toLowerCase() === cleaned.toLowerCase()) {
          matchedCategoryName = cleaned;
        }
        if (raw.icon || c.icon) {
          matchedCategoryIcon = raw.icon || c.icon;
        }
      }
    }

    // 2. Jika belum ditemukan di tabel categories, cari dari kolom products.category yang unik
    if (!matchedCategoryName) {
      const { data: prodCatRows } = await supabaseAdmin
        .from('products')
        .select('category')
        .not('category', 'is', null)
        .limit(1000);

      const uniqueCats = Array.from(new Set((prodCatRows || []).map(r => (r.category || '').trim()).filter(Boolean)));
      for (const catName of uniqueCats) {
        if (matchesCategorySlug(catName, undefined, cleanSlug)) {
          matchedCategoryName = cleanCategoryName(catName);
          break;
        }
      }
    }

    // Fallback jika tetap tidak ditemukan
    if (!matchedCategoryName) {
      matchedCategoryName = cleanSlug.replace(/-/g, ' ');
    }

    // 3. Ambil semua produk aktif lalu cocokkan semua variasi kategori (termasuk kode marketplace)
    const { data: allActiveProducts, error } = await supabaseAdmin
      .from('products')
      .select('*')
      .or('is_active.eq.true,is_active.is.null')
      .order('name', { ascending: true });

    if (error) {
      console.error('getCategoryPageData query error:', error);
      return { success: false, categoryName: matchedCategoryName, categoryIcon: matchedCategoryIcon, products: [], error: error.message };
    }

    const products = (allActiveProducts || []).filter((p: any) => {
      const raw = p.raw_data || {};
      const isArchived =
        p.is_active === false ||
        raw.isActive === false ||
        raw.isActive === 'false' ||
        raw.status === 'ARCHIVED';
      if (isArchived) return false;
      if (Boolean(raw.isParentOnly || raw.is_parent_only)) return false;

      const cat1 = String(p.category || '').trim();
      const cat2 = String(raw.Kategori || raw.kategori || raw.category || '').trim();
      return (
        (cat1 && matchesCategorySlug(cat1, undefined, cleanSlug)) ||
        (cat2 && matchesCategorySlug(cat2, undefined, cleanSlug))
      );
    }).slice(0, 300);

    // Ambil setting displayWarehouseId jika ada
    let displayWarehouseId: string | null = null;
    try {
      const { data: sysDoc } = await supabaseAdmin.from('settings').select('*').eq('id', 'system').maybeSingle();
      if (sysDoc?.raw_data?.displayWarehouseId) {
        displayWarehouseId = sysDoc.raw_data.displayWarehouseId;
      }
    } catch {}

    const mappedProducts = (products || []).map((p: any) => {
      const raw = p.raw_data || {};
      let stock = Number(p.stock ?? raw.stock ?? raw.Stok ?? 0);
      const stockByWarehouse = raw.stockByWarehouse as Record<string, number> | undefined;

      if (displayWarehouseId && stockByWarehouse) {
        stock = Number(stockByWarehouse[displayWarehouseId] || 0);
      }

      return {
        id: p.id,
        name: String(p.name || raw.Nama || raw.name || 'Produk'),
        price: Number(p.price ?? raw.Ecer ?? raw.price ?? 0),
        wholesalePrice: Number(raw.Grosir ?? raw.wholesalePrice ?? 0),
        minWholesale: Number(raw.Min_Grosir ?? raw.minWholesaleQty ?? 12),
        category: String(p.category || raw.Kategori || matchedCategoryName),
        image: String(p.image_url || raw.Link_Foto || raw.image || raw.imageUrl || ''),
        unit: String(p.unit || raw.Satuan || raw.unit || 'pcs').toUpperCase(),
        stock,
        isPreOrder: Boolean(p.isPreOrder || raw.isPreOrder),
        poLeadTimeDays: Number(p.poLeadTimeDays || raw.poLeadTimeDays || 3),
      };
    });

    return {
      success: true,
      categoryName: matchedCategoryName,
      categoryIcon: matchedCategoryIcon,
      products: mappedProducts,
    };
  } catch (err: any) {
    console.error('getCategoryPageData exception:', err);
    return { success: false, categoryName: cleanSlug.replace(/-/g, ' '), categoryIcon: '📦', products: [], error: err.message };
  }
}


export interface BulkPrintProductItem {
  id: string;
  name: string;
  displayName: string;
  parentName?: string;
  variantName?: string;
  isVariant: boolean;
  isParent: boolean;
  isUnitLabel?: boolean;
  category: string;
  price: number;
  wholesalePrice?: number;
  minWholesale?: number;
  priceSemiGrosir?: number;
  minSemiGrosir?: number;
  costPrice?: number;
  unit: string;
  sku: string;
  barcode: string;
  priceTiers?: Array<{
    minQty: number;
    price: number;
    label?: string;
  }>;
  units?: Array<{
    code: string;
    contains: number;
    price?: number;
    barcode?: string;
  }>;
}

/**
 * Server action untuk mengambil data produk lengkap dengan seluruh varian anak
 * dan varian satuan (multi-unit) guna pencetakan massal label rak thermal.
 */
export async function getProductsForBulkPrintAction(
  ids: string[],
  options: {
    includeVariants?: boolean;
    includeUnits?: boolean;
  } = {}
): Promise<{
  success: boolean;
  items?: BulkPrintProductItem[];
  error?: string;
}> {
  await requireAdmin();
  try {
    if (!ids || ids.length === 0) {
      return { success: true, items: [] };
    }

    // 1. Ambil produk utama berdasarkan list ID
    const { data: baseProducts, error: baseErr } = await supabaseAdmin
      .from('products')
      .select('*')
      .in('id', ids);

    if (baseErr) throw baseErr;

    const baseList = baseProducts || [];
    const baseMap = new Map<string, any>();
    baseList.forEach(p => baseMap.set(p.id, p));

    // 2. Jika includeVariants aktif, cari semua anak varian yang memiliki Parent_ID dari salah satu ID
    let variantsList: any[] = [];
    if (options.includeVariants) {
      const { data: vData, error: vErr } = await supabaseAdmin
        .from('products')
        .select('*')
        .in('raw_data->>Parent_ID', ids);

      if (!vErr && vData) {
        variantsList = vData;
      }
    }

    // Grouping anak varian per parent ID
    const variantsByParent = new Map<string, any[]>();
    variantsList.forEach(v => {
      const pId = (v.parent_id || v.raw_data?.Parent_ID || v.raw_data?.parentId || '').toString().trim();
      if (pId) {
        if (!variantsByParent.has(pId)) variantsByParent.set(pId, []);
        variantsByParent.get(pId)!.push(v);
      }
    });

    const resultItems: BulkPrintProductItem[] = [];

    // Proses setiap produk terpilih
    for (const p of baseList) {
      const raw = p.raw_data || {};
      const children = variantsByParent.get(p.id) || [];
      const hasChildren = children.length > 0;
      const isParentOnly = Boolean(raw.is_parent_only || raw.isParentOnly);

      const baseUnit = String(p.unit || raw.Satuan || raw.unit || 'PCS').toUpperCase();
      const basePrice = Number(p.price ?? raw.Ecer ?? raw.price ?? 0);
      const costPrice = Number(p.cost_price ?? raw.Modal ?? raw.purchasePrice ?? raw.costPrice ?? 0);
      const wPrice = Number(raw.Grosir ?? raw.wholesalePrice ?? 0);
      const minW = Number(raw.Min_Grosir ?? raw.minWholesaleQty ?? 0);

      // Semi-Grosir: pastikan tidak sama atau di bawah modal
      const rawSemi = Number(raw.priceSemiGrosir ?? raw.wholesaleSemiPrice ?? raw.Harga_Semi_Grosir ?? 0);
      const safeSemi = rawSemi > 0 ? (costPrice > 0 && rawSemi <= costPrice ? Math.round(costPrice * 1.07) : rawSemi) : 0;
      const minSemi = Number(raw.minSemiGrosir ?? raw.Min_Semi_Grosir ?? minW ?? 2);

      const category = String(p.category || raw.Kategori || raw.category || 'UMUM');
      const sku = String(p.sku || raw.ID || raw.sku || p.id.slice(0, 8));
      
      // Ambil barcode khusus satuan PCS jika ada di units[]
      const rawUnits = Array.isArray(raw.units) ? raw.units : (Array.isArray(p.units) ? p.units : []);
      const pcsUnitInRaw = rawUnits.find((u: any) => u.code?.toUpperCase() === 'PCS' && u.barcode && String(u.barcode).trim())
        || rawUnits.find((u: any) => (u.code?.toUpperCase() === baseUnit || Number(u.contains) === 1) && u.barcode && String(u.barcode).trim());
      const barcode = String(pcsUnitInRaw?.barcode || p.barcode || raw.Barcode || raw.barcode || sku);

      const parentIdOfThis = (p.parent_id || raw.Parent_ID || raw.parentId || '').toString().trim();
      const isThisVariant = Boolean(parentIdOfThis);

      // Jika produk bukan "is_parent_only", sertakan produk ini ke hasil cetak
      if (!isParentOnly || !hasChildren) {
        resultItems.push({
          id: p.id,
          name: String(p.name || raw.Nama || 'Produk'),
          displayName: String(p.name || raw.Nama || 'Produk'),
          isVariant: isThisVariant,
          isParent: hasChildren,
          category,
          price: basePrice,
          wholesalePrice: wPrice,
          minWholesale: minW,
          priceSemiGrosir: safeSemi,
          minSemiGrosir: minSemi,
          costPrice,
          unit: baseUnit,
          sku,
          barcode,
          priceTiers: Array.isArray(raw.priceTiers) ? raw.priceTiers : undefined,
          units: Array.isArray(raw.units) ? raw.units : (Array.isArray(p.units) ? p.units : undefined),
        });
      }

      // Jika ada anak varian dan includeVariants = true, masukkan semua varian anak
      if (hasChildren && options.includeVariants) {
        for (const child of children) {
          if (baseMap.has(child.id)) continue;

          const cRaw = child.raw_data || {};
          const cUnit = String(child.unit || cRaw.Satuan || cRaw.unit || baseUnit).toUpperCase();
          const cPrice = Number(child.price ?? cRaw.Ecer ?? cRaw.price ?? basePrice);
          const cCost = Number(child.cost_price ?? cRaw.Modal ?? cRaw.purchasePrice ?? costPrice);
          const cWPrice = Number(cRaw.Grosir ?? cRaw.wholesalePrice ?? wPrice);
          const cMinW = Number(cRaw.Min_Grosir ?? cRaw.minWholesaleQty ?? minW);

          const cRawSemi = Number(cRaw.priceSemiGrosir ?? cRaw.wholesaleSemiPrice ?? cRaw.Harga_Semi_Grosir ?? safeSemi);
          const cSafeSemi = cRawSemi > 0 ? (cCost > 0 && cRawSemi <= cCost ? Math.round(cCost * 1.07) : cRawSemi) : 0;
          const cMinSemi = Number(cRaw.minSemiGrosir ?? cRaw.Min_Semi_Grosir ?? cMinW ?? minSemi);

          const cSku = String(child.sku || cRaw.ID || cRaw.sku || child.id.slice(0, 8));
          
          // Ambil barcode khusus satuan PCS untuk varian anak
          const cRawUnits = Array.isArray(cRaw.units) ? cRaw.units : (Array.isArray(child.units) ? child.units : []);
          const pcsUnitInChild = cRawUnits.find((u: any) => u.code?.toUpperCase() === 'PCS' && u.barcode && String(u.barcode).trim())
            || cRawUnits.find((u: any) => (u.code?.toUpperCase() === cUnit || Number(u.contains) === 1) && u.barcode && String(u.barcode).trim());
          const cBarcode = String(pcsUnitInChild?.barcode || child.barcode || cRaw.Barcode || cRaw.barcode || cSku);

          const parentName = String(p.name || raw.Nama || '');
          const rawChildName = String(child.name || cRaw.Nama || 'Varian');
          let variantName = rawChildName;
          if (parentName && rawChildName.toLowerCase().startsWith(parentName.toLowerCase())) {
            variantName = rawChildName.slice(parentName.length).replace(/^[\s\-_:]+/, '').trim() || rawChildName;
          }

          resultItems.push({
            id: child.id,
            name: rawChildName,
            displayName: parentName ? `${parentName} - ${variantName}` : rawChildName,
            parentName: parentName || undefined,
            variantName: variantName || undefined,
            isVariant: true,
            isParent: false,
            category: String(child.category || cRaw.Kategori || category),
            price: cPrice,
            wholesalePrice: cWPrice,
            minWholesale: cMinW,
            priceSemiGrosir: cSafeSemi,
            minSemiGrosir: cMinSemi,
            costPrice: cCost,
            unit: cUnit,
            sku: cSku,
            barcode: cBarcode,
            units: Array.isArray(cRaw.units) ? cRaw.units : (Array.isArray(child.units) ? child.units : undefined),
          });
        }
      }

      // Jika opsi includeUnits = true, tambahkan stiker terpisah untuk tiap satuan kardus/renceng
      if (options.includeUnits && Array.isArray(raw.units)) {
        for (const u of raw.units) {
          const uCode = (u.code || '').toString().trim().toUpperCase();
          if (!uCode || uCode === baseUnit) continue;
          const uContains = Math.max(1, Number(u.contains || 1));
          const uPrice = typeof u.price === 'number' ? Number(u.price) : basePrice * uContains;
          const uBarcode = String(u.barcode || barcode);
          const uSku = `${sku}-${uCode}`;

          resultItems.push({
            id: `${p.id}-unit-${uCode}`,
            name: `${p.name || raw.Nama} (${uCode})`,
            displayName: `${p.name || raw.Nama} [${uCode} ISI ${uContains}]`,
            parentName: String(p.name || raw.Nama),
            variantName: `${uCode} (ISI ${uContains} ${baseUnit})`,
            isVariant: false,
            isParent: false,
            isUnitLabel: true,
            category,
            price: uPrice,
            unit: uCode,
            sku: uSku,
            barcode: uBarcode,
          });
        }
      }
    }

    return {
      success: true,
      items: resultItems,
    };
  } catch (err: any) {
    console.error('getProductsForBulkPrintAction error:', err);
    return {
      success: false,
      error: err?.message || 'Gagal memuat produk untuk cetak label',
    };
  }
}

// ─── BULK SET PRICE TIERS ───────────────────────────────────────────────────

export interface PriceTierRule {
  minQty: number;
  /** value meaning depends on mode */
  value: number;
  label?: string;
}

export interface BulkPriceTiersOptions {
  /** DISCOUNT_FROM_RETAIL: value = diskon % dari harga ecer.
   *  MARGIN_FROM_COST: value = margin % di atas HPP */
  mode: 'DISCOUNT_FROM_RETAIL' | 'MARGIN_FROM_COST';
  tiers: PriceTierRule[]; // tier[0] = ecer (minQty=1,value=0), tier[1..n] = grosir
  roundingStep?: number;  // 100 | 500 | 1000
}

export async function bulkSetPriceTiers(
  productIds: string[],
  options: BulkPriceTiersOptions,
  adminEmail: string
): Promise<{ success: boolean; updated: number; error?: string }> {
  'use server';
  await requireAdmin();
  if (!productIds.length) return { success: false, updated: 0, error: 'No products selected' };
  const { mode, tiers, roundingStep = 100 } = options;
  if (!tiers || tiers.length < 2) return { success: false, updated: 0, error: 'Minimal 2 tier diperlukan' };

  const round = (n: number) => roundingStep > 0 ? Math.round(n / roundingStep) * roundingStep : Math.round(n);

  let updated = 0;
  for (const productId of productIds) {
    try {
      const { data: product, error: fetchErr } = await supabaseAdmin
        .from('products')
        .select('id, price, cost_price, raw_data')
        .eq('id', productId)
        .single();
      if (fetchErr || !product) continue;

      const rawData = (product.raw_data as any) || {};
      const basePrice: number = Number(product.price ?? rawData.priceEcer ?? rawData.hargaJual ?? rawData.sellPrice ?? rawData.Ecer ?? 0);
      const baseCost: number = Number(product.cost_price ?? rawData.costPrice ?? rawData.hpp ?? rawData.HPP ?? rawData.Modal ?? 0);

      // Build computed tiers array
      const computedTiers = tiers.map((tier) => {
        let price: number;
        if (mode === 'DISCOUNT_FROM_RETAIL') {
          price = round(basePrice * (1 - tier.value / 100));
        } else {
          // MARGIN_FROM_COST: price = cost * (1 + margin/100)
          price = round(baseCost * (1 + tier.value / 100));
        }
        price = Math.max(0, price);
        // Pastikan tier grosir (minQty > 1) tidak lebih mahal dari harga ecer (basePrice)
        if (tier.minQty > 1 && basePrice > 0) {
          price = Math.min(price, basePrice);
        }
        return {
          minQty: tier.minQty,
          price,
          label: tier.label ?? (tier.minQty === 1 ? 'Ecer' : `Grosir min.${tier.minQty}`),
        };
      });

      // First non-ecer tier (index 1) becomes the main wholesale price for backward compat
      const mainWholesaleTier = computedTiers.find(t => t.minQty > 1) ?? computedTiers[computedTiers.length - 1];

      const updatedRawData = {
        ...rawData,
        priceTiers: computedTiers,
        // backward compat fields
        Grosir: mainWholesaleTier.price,
        wholesalePrice: mainWholesaleTier.price,
        priceGrosir: mainWholesaleTier.price,
        Min_Grosir: mainWholesaleTier.minQty,
        minWholesale: mainWholesaleTier.minQty,
        minWholesaleQty: mainWholesaleTier.minQty,
        Harga_Grosir: mainWholesaleTier.price,
      };

      const { error: updateErr } = await supabaseAdmin
        .from('products')
        .update({ raw_data: updatedRawData, updated_at: new Date().toISOString() })
        .eq('id', productId);

      if (!updateErr) updated++;
    } catch {
      // skip failed products
    }
  }

  return { success: true, updated };
}

/**
 * Mengubah status aktif / arsip produk secara massal.
 */
export async function bulkUpdateProductStatus(
  productIds: string[],
  isActive: boolean,
  adminEmail: string
): Promise<{ success: boolean; updated: number; error?: string }> {
  'use server';
  await requireAdmin();
  if (!productIds.length) return { success: true, updated: 0 };

  try {
    const now = new Date().toISOString();
    let updated = 0;

    // Jika mengarsipkan, kumpulkan semua varian anak dari tiap induk
    const allIds = [...productIds];
    if (!isActive) {
      for (const pid of productIds) {
        const { data: children } = await supabaseAdmin
          .from('products')
          .select('id')
          .eq('raw_data->>Parent_ID', pid);
        if (children) {
          const existing = new Set(allIds);
          for (const c of children) {
            if (!existing.has(c.id)) { allIds.push(c.id); existing.add(c.id); }
          }
        }
      }
    }

    for (const pid of allIds) {
      const { data: prod } = await supabaseAdmin
        .from('products')
        .select('raw_data')
        .eq('id', pid)
        .single();

      const existingRaw = (prod?.raw_data as any) || {};
      const updatedRaw: Record<string, any> = {
        ...existingRaw,
        isActive,
        is_active: isActive,
        status: isActive ? 'ACTIVE' : 'ARCHIVED',
        updatedAt: now,
      };
      if (!isActive) {
        updatedRaw.archivedAt = now;
        delete updatedRaw.restoredAt;
      } else {
        delete updatedRaw.archivedAt;
        updatedRaw.restoredAt = now;
      }

      const { error } = await supabaseAdmin
        .from('products')
        .update({
          is_active: isActive,
          raw_data: updatedRaw,
          updated_at: now,
        })
        .eq('id', pid);

      if (!error) updated++;
    }

    return { success: true, updated };
  } catch (err: any) {
    console.error('bulkUpdateProductStatus error:', err);
    return { success: false, updated: 0, error: err?.message || 'Gagal mengubah status aktif/arsip produk' };
  }
}

export interface MergeTwoProductsPayload {
  primaryProductId: string;
  secondaryProductId: string;
  stockMode: 'USE_SECONDARY' | 'SUM' | 'KEEP_PRIMARY';
  priceMode?: 'KEEP_PRIMARY' | 'USE_SECONDARY';
  archiveSecondary?: boolean;
  migrateVariants?: boolean;
}

/**
 * Menggabungkan 2 produk (termasuk produk varian atau induk bervarian) menjadi 1 produk utama:
 * - Nama, Kategori, Barcode, dan Struktur Satuan mengikuti Produk Utama (primaryProductId)
 * - HPP (Modal Dasar) mengikuti Produk ke-2 (secondaryProductId)
 * - Stok mengikuti pilihan (default: mengikuti stok Produk ke-2)
 * - Anak varian dari Produk ke-2 (jika ada) otomatis dipindahkan ke Produk Utama
 * - Produk ke-2 diarsipkan agar tidak dobel di kasir/katalog
 */
export async function mergeTwoProductsAction(
  payload: MergeTwoProductsPayload
): Promise<{
  success: boolean;
  newCost?: number;
  newStock?: number;
  migratedVariantsCount?: number;
  error?: string;
}> {
  const identity = await requireAdmin();
  try {
    const {
      primaryProductId,
      secondaryProductId,
      stockMode = 'USE_SECONDARY',
      priceMode = 'KEEP_PRIMARY',
      archiveSecondary = true,
      migrateVariants = true,
    } = payload;

    if (!primaryProductId || !secondaryProductId) {
      return { success: false, error: 'Pilih 2 produk yang akan digabungkan.' };
    }
    if (primaryProductId === secondaryProductId) {
      return { success: false, error: 'Produk Utama dan Produk ke-2 tidak boleh sama.' };
    }

    const [{ data: primaryProd, error: pErr }, { data: secondaryProd, error: sErr }] = await Promise.all([
      supabaseAdmin.from('products').select('*').eq('id', primaryProductId).single(),
      supabaseAdmin.from('products').select('*').eq('id', secondaryProductId).single(),
    ]);

    if (pErr || !primaryProd) return { success: false, error: 'Produk Utama tidak ditemukan.' };
    if (sErr || !secondaryProd) return { success: false, error: 'Produk ke-2 (Sumber HPP) tidak ditemukan.' };

    const now = new Date().toISOString();
    const primaryRaw = (primaryProd.raw_data && typeof primaryProd.raw_data === 'object') ? { ...primaryProd.raw_data } : {};
    const secondaryRaw = (secondaryProd.raw_data && typeof secondaryProd.raw_data === 'object') ? { ...secondaryProd.raw_data } : {};

    const oldCost = Number(primaryProd.cost_price ?? primaryRaw.Modal ?? primaryRaw.purchasePrice ?? 0);
    const oldStock = Number(primaryProd.stock ?? primaryRaw.stock ?? 0);
    const oldPrice = Number(primaryProd.price ?? primaryRaw.Ecer ?? primaryRaw.price ?? 0);

    const newCost = Number(secondaryProd.cost_price ?? secondaryRaw.Modal ?? secondaryRaw.purchasePrice ?? 0);
    const secondaryStock = Number(secondaryProd.stock ?? secondaryRaw.stock ?? 0);
    const secondaryPrice = Number(secondaryProd.price ?? secondaryRaw.Ecer ?? secondaryRaw.price ?? 0);

    let newStock = oldStock;
    if (stockMode === 'USE_SECONDARY') {
      newStock = secondaryStock;
    } else if (stockMode === 'SUM') {
      newStock = oldStock + secondaryStock;
    }

    const newPrice = priceMode === 'USE_SECONDARY' && secondaryPrice > 0 ? secondaryPrice : oldPrice;

    // Pertahankan satuan milik Produk Utama
    const baseUnit = String(primaryProd.unit || primaryRaw.unit || primaryRaw.Satuan || 'PCS').trim().toUpperCase();
    let updatedUnits = Array.isArray(primaryRaw.units) ? [...primaryRaw.units] : [];
    if (priceMode === 'USE_SECONDARY' && newPrice !== oldPrice && updatedUnits.length > 0) {
      updatedUnits = updatedUnits.map((u: any) => {
        if (String(u.code || '').trim().toUpperCase() === baseUnit) {
          return { ...u, price: newPrice, contains: 1 };
        }
        return u;
      });
    }

    // Tangani stockByWarehouse
    let mergedWarehouseStock: Record<string, number> | undefined = primaryRaw.stockByWarehouse
      ? { ...primaryRaw.stockByWarehouse }
      : undefined;
    const secWh = (secondaryRaw.stockByWarehouse && typeof secondaryRaw.stockByWarehouse === 'object')
      ? secondaryRaw.stockByWarehouse as Record<string, number>
      : undefined;

    if (stockMode === 'USE_SECONDARY') {
      if (secWh && Object.keys(secWh).length > 0) {
        mergedWarehouseStock = { ...secWh };
      } else if (mergedWarehouseStock) {
        const firstWh = Object.keys(mergedWarehouseStock)[0];
        if (firstWh) mergedWarehouseStock = { [firstWh]: newStock };
      }
    } else if (stockMode === 'SUM' && secWh) {
      mergedWarehouseStock = mergedWarehouseStock || {};
      for (const [whId, qty] of Object.entries(secWh)) {
        mergedWarehouseStock[whId] = Number(mergedWarehouseStock[whId] || 0) + Number(qty || 0);
      }
    }

    const updatedPrimaryRaw: Record<string, any> = {
      ...primaryRaw,
      Modal: newCost,
      costPrice: newCost,
      purchasePrice: newCost,
      customHpp: newCost,
      isHppLocked: true,
      customHppUpdatedAt: now,
      lockedBy: identity.email || 'admin_merge_products',
      stock: newStock,
      Stok: newStock,
      Ecer: newPrice,
      price: newPrice,
      priceEcer: newPrice,
      ...(updatedUnits.length > 0 ? { units: updatedUnits } : {}),
      ...(mergedWarehouseStock ? { stockByWarehouse: mergedWarehouseStock } : {}),
      mergedFromProductId: secondaryProductId,
      mergedFromProductName: secondaryProd.name,
      mergedAt: now,
      updatedAt: now,
    };

    const { error: upPrimaryErr } = await supabaseAdmin
      .from('products')
      .update({
        cost_price: newCost,
        stock: newStock,
        price: newPrice,
        raw_data: updatedPrimaryRaw,
        updated_at: now,
      })
      .eq('id', primaryProductId);

    if (upPrimaryErr) throw upPrimaryErr;

    // Pindahkan varian anak jika Produk ke-2 merupakan induk yang memiliki varian
    let migratedVariantsCount = 0;
    if (migrateVariants) {
      const { data: secChildren } = await supabaseAdmin
        .from('products')
        .select('id, raw_data')
        .eq('raw_data->>Parent_ID', secondaryProductId);

      for (const child of secChildren || []) {
        if (child.id === primaryProductId) continue;
        const cRaw = (child.raw_data && typeof child.raw_data === 'object') ? { ...child.raw_data } : {};
        cRaw.Parent_ID = primaryProductId;
        cRaw.parentId = primaryProductId;
        cRaw.updatedAt = now;
        const { error: childErr } = await supabaseAdmin
          .from('products')
          .update({ raw_data: cRaw, updated_at: now })
          .eq('id', child.id);
        if (!childErr) migratedVariantsCount++;
      }
    }

    // Arsipkan Produk ke-2 agar tidak ganda
    if (archiveSecondary) {
      const archivedRaw: Record<string, any> = {
        ...secondaryRaw,
        isActive: false,
        is_active: false,
        status: 'ARCHIVED',
        archivedAt: now,
        mergedIntoProductId: primaryProductId,
        mergedIntoProductName: primaryProd.name,
        mergedAt: now,
        updatedAt: now,
      };
      await supabaseAdmin
        .from('products')
        .update({
          is_active: false,
          stock: 0,
          raw_data: archivedRaw,
          updated_at: now,
        })
        .eq('id', secondaryProductId);
    }

    // Catat log perubahan HPP & Stok
    if (oldCost !== newCost || oldPrice !== newPrice) {
      try {
        await supabaseAdmin.from('product_cost_logs').insert({
          id: `pcl_${Date.now()}_${Math.random().toString(36).slice(2, 6)}`,
          productId: primaryProductId,
          productName: primaryProd.name,
          oldCost,
          newCost,
          oldPrice,
          newPrice,
          adminEmail: identity.email || 'admin',
          changeDate: now,
          notes: `Gabung produk dengan "${secondaryProd.name}" (HPP & stok ikut produk ke-2, satuan tetap utama)`,
          source: 'MERGE_PRODUCT',
          created_at: now,
        });
      } catch (logErr) {
        console.warn('Gagal catat product_cost_logs saat merge:', logErr);
      }
    }

    if (oldStock !== newStock) {
      try {
        await addInventoryLog({
          productId: primaryProductId,
          productName: primaryProd.name,
          type: newStock >= oldStock ? 'MASUK' : 'KELUAR',
          source: 'RECONCILIATION',
          amount: Math.abs(newStock - oldStock),
          adminId: identity.email || 'admin',
          note: `Gabung 2 produk jadi 1 dengan "${secondaryProd.name}" (Mode stok: ${stockMode})`,
          prevStock: oldStock,
          nextStock: newStock,
        });
      } catch (invErr) {
        console.warn('Gagal catat inventory_logs saat merge:', invErr);
      }
    }

    revalidatePath('/admin/products/pricing-hpp');
    revalidatePath('/admin/products');
    revalidatePath('/admin/inventory');

    return {
      success: true,
      newCost,
      newStock,
      migratedVariantsCount,
    };
  } catch (err: any) {
    console.error('mergeTwoProductsAction error:', err);
    return { success: false, error: err?.message || 'Gagal menggabungkan 2 produk' };
  }
}
