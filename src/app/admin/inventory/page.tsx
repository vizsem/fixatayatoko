'use client';

import { useEffect, useState, useCallback, useMemo } from 'react';
import { Toaster } from 'react-hot-toast';
import notify from '@/lib/notify';
import {
  Package, Search, AlertTriangle, Warehouse, TrendingDown,
  ArrowDown, ArrowUp, RefreshCw, Filter, BarChart2, CheckCircle, XCircle, Ban,
  DollarSign, Camera, Download, X, Calendar
} from 'lucide-react';
import { getInventoryBatches, getLowStockProducts, getInventoryMovements, adjustStock, getWarehouses, updateProductExpiryDate } from '@/lib/actions/inventory.actions';
import HppCalculatorModal from '@/components/admin/inventory/HppCalculatorModal';
import CameraBarcodeScannerModal from '@/components/scanner/CameraBarcodeScannerModal';

/** Compute stock expressed in each configured unit */
function stockInUnits(stock: number, units?: { code: string; contains?: number }[]): { code: string; qty: number }[] {
  if (!units || units.length === 0) return [];
  return units
    .filter(u => u.contains && u.contains > 1)
    .map(u => ({ code: u.code, qty: Math.floor(stock / u.contains!) }))
    .filter(u => u.qty > 0);
}

/** Ambang batas "hampir kedaluwarsa": 30 hari dalam milidetik. */
const EXPIRY_SOON_MS = 30 * 24 * 60 * 60 * 1000;

/**
 * Selisih waktu (ms) dari sekarang menuju tanggal kedaluwarsa.
 * Diletakkan di module scope agar `Date.now()` tidak dipanggil saat render.
 */
function msUntilExpiry(expiryDate: string): number {
  return new Date(expiryDate).getTime() - Date.now();
}

/** Compact unit-breakdown badges */
function StockUnitDisplay({ stock, units }: { stock: number; units?: { code: string; contains?: number }[] }) {
  const conversions = stockInUnits(stock, units);
  if (conversions.length === 0) return null;
  return (
    <div className="flex flex-wrap gap-0.5 mt-0.5">
      {conversions.map(c => (
        <span key={c.code} className="text-xs font-bold bg-blue-50 border border-blue-100 text-blue-600 rounded px-1 py-0.5 uppercase">
          {c.qty} {c.code}
        </span>
      ))}
    </div>
  );
}

type Tab = 'batches' | 'lowstock' | 'movements';

type StockBatchFilter = 'all' | 'in_stock' | 'out_of_stock' | 'expiring';
type MovementTypeFilter = 'ALL' | 'IN' | 'OUT' | 'ADJUST';

export default function AdminInventory() {
  const [loading, setLoading] = useState(true);
  const [tab, setTab] = useState<Tab>('batches');
  const [batches, setBatches] = useState<any[]>([]);
  const [lowStock, setLowStock] = useState<any[]>([]);
  const [movements, setMovements] = useState<any[]>([]);
  const [warehouses, setWarehouses] = useState<any[]>([]);
  const [warehouseFilter, setWarehouseFilter] = useState('all');
  const [stockFilter, setStockFilter] = useState<StockBatchFilter>('all');
  const [movementTypeFilter, setMovementTypeFilter] = useState<MovementTypeFilter>('ALL');
  const [search, setSearch] = useState('');
  const [scannerOpen, setScannerOpen] = useState(false);
  const [adjustModal, setAdjustModal] = useState(false);
  const [adjustMode, setAdjustMode] = useState<'SET' | 'DELTA'>('SET');
  const [targetStockInput, setTargetStockInput] = useState<string | number>('');
  const [adjustForm, setAdjustForm] = useState<{ productId: string; warehouseId: string; quantity: string | number; notes: string }>({ productId: '', warehouseId: '', quantity: '', notes: '' });
  const [saving, setSaving] = useState(false);
  const [quickAdjust, setQuickAdjust] = useState<{ batchId: string; value: string } | null>(null);
  const [quickExp, setQuickExp] = useState<{ batchId: string; productId: string; value: string } | null>(null);
  const [hppModalOpen, setHppModalOpen] = useState(false);

  // Pagination state
  const [currentPage, setCurrentPage] = useState(1);
  const [itemsPerPage, setItemsPerPage] = useState(50);

  // Derive products directly from batches (saves redundant ~3-5MB getProducts fetch)
  const products = useMemo(() => {
    const map = new Map<string, any>();
    batches.forEach((b: any) => {
      const p = b.product;
      if (!p || !p.id) return;
      if (!map.has(p.id)) {
        map.set(p.id, {
          id: p.id,
          name: p.name,
          sku: p.sku,
          unit: p.unit,
          units: p.units,
          costPrice: p.costPrice || 0,
          priceEcer: b.incomingPrice || p.costPrice || 0,
          stock: 0,
          isActive: p.isActive !== false,
          stockByWarehouse: {},
          raw_data: {
            stockByWarehouse: {},
            unit: p.unit,
          },
        });
      }
      const item = map.get(p.id);
      item.stock += Number(b.quantity || 0);
      item.stockByWarehouse[b.warehouseId] = Number(b.quantity || 0);
      item.raw_data.stockByWarehouse[b.warehouseId] = Number(b.quantity || 0);
    });
    return Array.from(map.values()).sort((a, b) => a.name.localeCompare(b.name));
  }, [batches]);

  const load = useCallback(async () => {
    setLoading(true);
    const [b, ls, m, w] = await Promise.all([
      getInventoryBatches(),
      getLowStockProducts(10),
      getInventoryMovements({ limit: 100 }),
      getWarehouses(),
    ]);
    setBatches(b);
    setLowStock(ls);
    setMovements(m);
    setWarehouses(w);
    setLoading(false);
  }, []);

  useEffect(() => {
    const wh = new URLSearchParams(window.location.search).get('warehouseId');
    if (wh) setWarehouseFilter(wh);
    load();
  }, [load]);

  const activeBatchesCount = useMemo(() => batches.length, [batches]);

  const filteredBatches = useMemo(() => {
    const q = search.trim().toLowerCase();
    return batches.filter(b => {
      const matchWarehouse = warehouseFilter === 'all' || b.warehouseId === warehouseFilter;
      if (!matchWarehouse) return false;

      if (q) {
        const unitBarcodes = Array.isArray(b.product?.units)
          ? b.product.units.map((u: any) => String(u.barcode || u.Barcode || '').toLowerCase())
          : [];
        const matchSearch =
          (b.product?.name || '').toLowerCase().includes(q) ||
          (b.product?.sku || '').toLowerCase().includes(q) ||
          (b.product?.barcode || '').toLowerCase().includes(q) ||
          (b.batchNumber || '').toLowerCase().includes(q) ||
          unitBarcodes.some((bc: string) => bc.includes(q));
        if (!matchSearch) return false;
      }

      if (stockFilter === 'in_stock') return Number(b.quantity || 0) > 0;
      if (stockFilter === 'out_of_stock') return Number(b.quantity || 0) <= 0;
      if (stockFilter === 'expiring') {
        if (!b.expiryDate) return false;
        const diff = msUntilExpiry(b.expiryDate);
        return diff > 0 && diff < EXPIRY_SOON_MS;
      }
      return true;
    });
  }, [batches, warehouseFilter, search, stockFilter]);

  // Reset pagination when search / filter changes
  useEffect(() => {
    setCurrentPage(1);
  }, [search, warehouseFilter, stockFilter]);

  const totalPages = Math.ceil(filteredBatches.length / itemsPerPage);
  const paginatedBatches = useMemo(() => {
    const start = (currentPage - 1) * itemsPerPage;
    return filteredBatches.slice(start, start + itemsPerPage);
  }, [filteredBatches, currentPage, itemsPerPage]);

  const filteredLowStock = useMemo(() => {
    const q = search.trim().toLowerCase();
    return lowStock.filter(p => {
      if (!q) return true;
      return (p.name || '').toLowerCase().includes(q) || (p.sku || '').toLowerCase().includes(q);
    });
  }, [lowStock, search]);

  const filteredMovements = useMemo(() => {
    const q = search.trim().toLowerCase();
    return movements.filter((m: any) => {
      const isIn = m.type === 'IN' || m.type === 'MASUK';
      const isOut = m.type === 'OUT' || m.type === 'KELUAR';
      if (movementTypeFilter === 'IN' && !isIn) return false;
      if (movementTypeFilter === 'OUT' && !isOut) return false;
      if (movementTypeFilter === 'ADJUST' && (isIn || isOut)) return false;
      if (!q) return true;
      return (
        (m.product?.name || '').toLowerCase().includes(q) ||
        (m.batch?.batchNumber || '').toLowerCase().includes(q) ||
        (m.reference || '').toLowerCase().includes(q) ||
        (m.warehouse?.name || '').toLowerCase().includes(q)
      );
    });
  }, [movements, search, movementTypeFilter]);

  const handleExportCsv = () => {
    if (filteredBatches.length === 0) {
      notify.error('Tidak ada data batch untuk diexport');
      return;
    }
    const escapeCsv = (val: unknown) => `"${String(val ?? '').replace(/"/g, '""')}"`;
    const headers = ['Produk', 'SKU', 'Gudang', 'No. Batch', 'Qty', 'Satuan', 'Harga Modal', 'Expired'];
    const lines = [
      headers.map(escapeCsv).join(','),
      ...filteredBatches.map(b => [
        b.product?.name || '',
        b.product?.sku || '',
        b.warehouse?.name || '',
        b.batchNumber || '',
        Number(b.quantity || 0),
        b.product?.unit || 'PCS',
        Number(b.incomingPrice || b.product?.costPrice || 0),
        b.expiryDate ? new Date(b.expiryDate).toLocaleDateString('id-ID') : '',
      ].map(escapeCsv).join(',')),
    ];
    const blob = new Blob(['\uFEFF' + lines.join('\n')], { type: 'text/csv;charset=utf-8;' });
    const url = URL.createObjectURL(blob);
    const a = document.createElement('a');
    a.href = url;
    a.download = `inventori-${warehouseFilter}-${new Date().toISOString().slice(0, 10)}.csv`;
    a.click();
    URL.revokeObjectURL(url);
    notify.success(`Berhasil export ${filteredBatches.length} batch`);
  };

  const handleAdjust = async () => {
    if (!adjustForm.productId || !adjustForm.warehouseId) {
      notify.error('Pilih produk dan gudang terlebih dahulu');
      return;
    }

    const selectedProd = products.find(p => p.id === adjustForm.productId);
    const raw = selectedProd?.raw_data || {};
    const stockMap = raw.stockByWarehouse || { 'gudang-utama': selectedProd?.stock || 0 };
    const curWhStock = Number(stockMap[adjustForm.warehouseId] ?? (adjustForm.warehouseId === 'gudang-utama' ? (selectedProd?.stock || 0) : 0));
    const unit = selectedProd?.unit || raw.unit || 'pcs';

    let delta = 0;
    if (adjustMode === 'SET') {
      const target = Number(targetStockInput);
      if (targetStockInput === '' || isNaN(target) || target < 0) {
        notify.error('Masukkan stok fisik aktual yang valid (minimal 0)');
        return;
      }
      delta = target - curWhStock;
      if (delta === 0) {
        notify.error('Stok fisik sama dengan stok sistem, tidak ada perubahan');
        return;
      }
    } else {
      delta = Number(adjustForm.quantity);
      if (adjustForm.quantity === '' || isNaN(delta) || delta === 0) {
        notify.error('Masukkan jumlah perubahan selain 0');
        return;
      }
      if (delta < 0 && Math.abs(delta) > curWhStock) {
        notify.error(`Pengurangan (${Math.abs(delta)} ${unit}) melebihi stok yang ada di gudang ini (${curWhStock} ${unit})! Stok tidak boleh minus.`);
        return;
      }
    }

    setSaving(true);
    const result = await adjustStock({
      productId: adjustForm.productId,
      warehouseId: adjustForm.warehouseId,
      quantity: delta,
      notes: adjustForm.notes || (adjustMode === 'SET' ? `Set stok fisik ke ${targetStockInput} ${unit}` : undefined),
    });

    if (result.success) {
      notify.success('Stok berhasil disesuaikan');
      setAdjustModal(false);
      setAdjustForm({ productId: '', warehouseId: '', quantity: '', notes: '' });
      setTargetStockInput('');
      await load();
    } else {
      notify.error(result.error || 'Gagal menyesuaikan stok');
    }
    setSaving(false);
  };

  const handleSaveQuickExp = async (productId: string, dateVal: string) => {
    setSaving(true);
    const res = await updateProductExpiryDate(productId, dateVal || null);
    setSaving(false);
    if (res.success) {
      notify.success(dateVal ? 'Tanggal expired diperbarui' : 'Tanggal expired dihapus');
      setQuickExp(null);
      await load();
    } else {
      notify.error(res.error || 'Gagal memperbarui expired');
    }
  };

  const totalBatchQty = batches.reduce((sum, b) => sum + b.quantity, 0);
  const totalNilaiStok = batches.reduce((sum, b) => sum + (b.quantity * (b.incomingPrice || b.product?.costPrice || 0)), 0);
  const expiringSoon = batches.filter(b => {
    if (!b.expiryDate) return false;
    const diff = msUntilExpiry(b.expiryDate);
    return diff > 0 && diff < EXPIRY_SOON_MS; // 30 hari
  }).length;

  const tabs: { key: Tab; label: string; count: number }[] = [
    { key: 'batches', label: 'Batch Stok', count: batches.length },
    { key: 'lowstock', label: 'Stok Rendah', count: lowStock.length },
    { key: 'movements', label: 'Pergerakan', count: movements.length },
  ];

  return (
    <>
      <Toaster />
      <div className="bg-gray-50 p-3 md:p-5">
        {/* Header */}
        <div className="flex flex-col sm:flex-row sm:items-center justify-between gap-3 mb-6">
          <div>
            <h1 className="text-xl font-black text-gray-900">Manajemen Inventori</h1>
            <p className="text-xs text-gray-500 mt-0.5">FEFO (First Expired First Out) aktif · Menampilkan Produk Aktif</p>
          </div>
          <div className="flex flex-wrap items-center gap-2">
            <button
              onClick={handleExportCsv}
              className="flex items-center gap-1.5 bg-white border border-gray-200 text-gray-700 px-3 py-2.5 rounded-xl text-sm font-bold hover:bg-gray-50 shadow-sm"
              title="Export daftar batch sesuai filter ke CSV/Excel"
            >
              <Download size={15} /> Export
            </button>
            <button
              onClick={() => setHppModalOpen(true)}
              className="flex items-center gap-2 bg-gradient-to-r from-amber-500 to-orange-600 text-white px-3.5 py-2.5 rounded-xl text-sm font-bold hover:from-amber-600 hover:to-orange-700 shadow-sm transition-all"
              title="Buka Kalkulator & Skema Penentuan HPP Modal Produk"
            >
              <DollarSign size={16} /> Kalkulator HPP
            </button>
            <button onClick={load} className="flex items-center gap-2 bg-white border border-gray-200 text-gray-700 px-3 py-2.5 rounded-xl text-sm font-bold hover:bg-gray-50 shadow-sm">
              <RefreshCw size={15} /> Refresh
            </button>
            <button onClick={() => setAdjustModal(true)} className="flex items-center gap-2 bg-blue-600 text-white px-4 py-2.5 rounded-xl text-sm font-bold hover:bg-blue-700 shadow-sm">
              <BarChart2 size={16} /> Sesuaikan Stok
            </button>
          </div>
        </div>

        {/* Stats */}
        <div className="grid grid-cols-2 sm:grid-cols-3 lg:grid-cols-5 gap-3 mb-5">
          <div className="bg-white rounded-2xl border border-gray-100 shadow-sm p-3.5 sm:p-4">
            <p className="text-xs text-gray-400 font-medium mb-1">Total Batch Aktif</p>
            <p className="text-xl sm:text-2xl font-black text-gray-900 tabular-nums">{activeBatchesCount}</p>
          </div>
          <div className="bg-emerald-50 rounded-2xl border border-emerald-100 shadow-sm p-3.5 sm:p-4">
            <p className="text-xs text-emerald-600 font-medium mb-1 flex items-center gap-1">
              <CheckCircle size={12} /> Total Unit
            </p>
            <p className="text-xl sm:text-2xl font-black text-emerald-700 tabular-nums">{totalBatchQty.toLocaleString('id-ID')}</p>
          </div>
          <div className="bg-purple-50 rounded-2xl border border-purple-100 shadow-sm p-3.5 sm:p-4">
            <p className="text-xs text-purple-500 font-medium mb-1 flex items-center gap-1"><DollarSign size={12} />Nilai Stok</p>
            <p className="text-base sm:text-xl font-black text-purple-700 tabular-nums truncate">
              {new Intl.NumberFormat('id-ID', { style: 'currency', currency: 'IDR', maximumFractionDigits: 0 }).format(totalNilaiStok)}
            </p>
          </div>
          <button
            type="button"
            onClick={() => {
              setTab('batches');
              setStockFilter(prev => prev === 'expiring' ? 'all' : 'expiring');
            }}
            className={`text-left rounded-2xl border shadow-sm p-3.5 sm:p-4 transition-all ${
              stockFilter === 'expiring' && tab === 'batches'
                ? 'bg-amber-100 border-amber-400 ring-2 ring-amber-300'
                : 'bg-amber-50 border-amber-100 hover:border-amber-300'
            }`}
          >
            <p className="text-xs text-amber-600 font-medium mb-1">Exp. &lt; 30 hari</p>
            <p className="text-xl sm:text-2xl font-black text-amber-700 tabular-nums">{expiringSoon}</p>
          </button>
          <button
            type="button"
            onClick={() => setTab('lowstock')}
            className={`text-left col-span-2 sm:col-span-1 rounded-2xl border shadow-sm p-3.5 sm:p-4 transition-all ${
              tab === 'lowstock'
                ? 'bg-red-100 border-red-400 ring-2 ring-red-300'
                : 'bg-red-50 border-red-100 hover:border-red-300'
            }`}
          >
            <p className="text-xs text-red-500 font-medium mb-1">Stok Rendah</p>
            <p className="text-xl sm:text-2xl font-black text-red-700 tabular-nums">{lowStock.length}</p>
          </button>
        </div>

        {/* Tabs */}
        <div className="bg-white rounded-2xl border border-gray-100 shadow-sm overflow-hidden">
          <div className="flex border-b border-gray-100 overflow-x-auto no-scrollbar">
            {tabs.map(t => (
              <button
                key={t.key}
                onClick={() => setTab(t.key)}
                className={`flex-1 min-w-[115px] py-3 px-3 text-xs sm:text-sm font-bold transition-colors flex items-center justify-center gap-1.5 whitespace-nowrap ${tab === t.key ? 'text-blue-600 border-b-2 border-blue-600 bg-blue-50/50' : 'text-gray-500 hover:text-gray-700'}`}
              >
                {t.label}
                <span className={`px-2 py-0.5 rounded-full text-xs ${tab === t.key ? 'bg-blue-100 text-blue-600' : 'bg-gray-100 text-gray-500'}`}>
                  {t.count}
                </span>
              </button>
            ))}
          </div>

          <div className="p-3 sm:p-4">
            {/* Search & Filters for all tabs */}
            <div className="flex flex-col lg:flex-row items-stretch lg:items-center justify-between gap-3 mb-4">
              <div className="flex flex-col sm:flex-row gap-2.5 flex-1">
                <div className="relative flex-1 flex items-center gap-1.5">
                  <div className="relative flex-1">
                    <Search size={15} className="absolute left-3 top-1/2 -translate-y-1/2 text-gray-400" />
                    <input
                      value={search}
                      onChange={e => setSearch(e.target.value)}
                      placeholder={tab === 'movements' ? 'Cari produk, batch, gudang, atau referensi...' : 'Cari produk, SKU, barcode, atau batch...'}
                      className="w-full pl-9 pr-8 py-2 text-sm bg-gray-50 border border-gray-200 rounded-xl focus:outline-none focus:ring-2 focus:ring-blue-500"
                    />
                    {search && (
                      <button
                        type="button"
                        onClick={() => setSearch('')}
                        className="absolute right-2.5 top-1/2 -translate-y-1/2 text-gray-400 hover:text-gray-600"
                        title="Bersihkan pencarian"
                      >
                        <X size={14} />
                      </button>
                    )}
                  </div>
                  <button
                    type="button"
                    onClick={() => setScannerOpen(true)}
                    className="p-2.5 bg-blue-50 text-blue-600 border border-blue-200 rounded-xl hover:bg-blue-600 hover:text-white transition-colors shrink-0"
                    title="Scan Barcode Kamera"
                  >
                    <Camera size={17} />
                  </button>
                </div>
                {tab === 'batches' && (
                  <select
                    value={warehouseFilter}
                    onChange={e => setWarehouseFilter(e.target.value)}
                    className="px-3 py-2 text-sm border border-gray-200 rounded-xl bg-gray-50 focus:outline-none focus:ring-2 focus:ring-blue-500"
                  >
                    <option value="all">Semua Gudang</option>
                    {warehouses.map((w: any) => <option key={w.id} value={w.id}>{w.name}</option>)}
                  </select>
                )}
              </div>

              {tab === 'batches' && (
                <div className="flex items-center border border-gray-200 bg-gray-100/80 p-1 rounded-xl gap-1 overflow-x-auto no-scrollbar shrink-0">
                  {([
                    { key: 'all', label: 'Semua' },
                    { key: 'in_stock', label: 'Ada Stok (> 0)' },
                    { key: 'out_of_stock', label: 'Stok 0' },
                    { key: 'expiring', label: 'Exp. < 30h' },
                  ] as const).map(f => (
                    <button
                      key={f.key}
                      type="button"
                      onClick={() => setStockFilter(f.key)}
                      className={`px-2.5 py-1.5 rounded-lg text-xs font-bold whitespace-nowrap transition-all ${
                        stockFilter === f.key ? 'bg-white text-blue-700 shadow-sm' : 'text-gray-600 hover:text-gray-900'
                      }`}
                    >
                      {f.label}
                    </button>
                  ))}
                </div>
              )}

              {tab === 'movements' && (
                <div className="flex items-center border border-gray-200 bg-gray-100/80 p-1 rounded-xl gap-1 overflow-x-auto no-scrollbar shrink-0">
                  {([
                    { key: 'ALL', label: 'Semua' },
                    { key: 'IN', label: 'Masuk' },
                    { key: 'OUT', label: 'Keluar' },
                    { key: 'ADJUST', label: 'Penyesuaian' },
                  ] as const).map(f => (
                    <button
                      key={f.key}
                      type="button"
                      onClick={() => setMovementTypeFilter(f.key)}
                      className={`px-2.5 py-1.5 rounded-lg text-xs font-bold whitespace-nowrap transition-all ${
                        movementTypeFilter === f.key ? 'bg-white text-blue-700 shadow-sm' : 'text-gray-600 hover:text-gray-900'
                      }`}
                    >
                      {f.label}
                    </button>
                  ))}
                </div>
              )}
            </div>

            {loading ? (
              <div className="flex justify-center py-12"><div className="animate-spin rounded-full h-8 w-8 border-b-2 border-blue-600" /></div>
            ) : (
              <>
                {/* Batches Tab */}
                {tab === 'batches' && (
                  <>
                    {/* Mobile Card View */}
                    <div className="md:hidden space-y-2.5">
                      {filteredBatches.length === 0 ? (
                        <div className="text-center py-8 text-gray-400 text-sm">Tidak ada data batch</div>
                      ) : paginatedBatches.map(b => {
                        const isExpiringSoon = b.expiryDate && msUntilExpiry(b.expiryDate) < EXPIRY_SOON_MS;
                        const isExpired = b.expiryDate && new Date(b.expiryDate) < new Date();
                        const costVal = b.incomingPrice || b.product?.costPrice || 0;
                        return (
                          <div
                            key={b.id}
                            className={`rounded-2xl border p-3.5 space-y-2.5 ${
                              isExpired ? 'bg-red-50/70 border-red-200' :
                              isExpiringSoon ? 'bg-amber-50/70 border-amber-200' :
                              'bg-white border-gray-200'
                            }`}
                          >
                            <div className="flex items-start justify-between gap-2">
                              <div className="min-w-0">
                                <p className="font-bold text-sm text-gray-900 leading-snug">{b.product.name}</p>
                                <p className="text-xs text-gray-400 font-mono truncate">{b.product.sku} · {b.batchNumber}</p>
                              </div>
                              <span className="shrink-0 text-[11px] font-bold px-2 py-0.5 rounded-lg bg-slate-100 text-slate-700">
                                {b.warehouse.name}
                              </span>
                            </div>

                            <div className="flex items-center justify-between gap-2 pt-1 border-t border-gray-100">
                              <div>
                                <span className={`inline-block px-2.5 py-1 rounded-lg text-xs font-bold ${
                                  b.quantity < 5 ? 'bg-red-100 text-red-700' :
                                  b.quantity < 10 ? 'bg-amber-100 text-amber-700' :
                                  'bg-emerald-100 text-emerald-700'
                                }`}>
                                  {b.quantity} {b.product.unit}
                                </span>
                                <StockUnitDisplay stock={b.quantity} units={b.product.units} />
                              </div>
                              <div className="text-right text-xs">
                                <p className="font-bold text-gray-800">
                                  {costVal > 0
                                    ? new Intl.NumberFormat('id-ID', { style: 'currency', currency: 'IDR', maximumFractionDigits: 0 }).format(costVal)
                                    : 'Modal: —'}
                                </p>
                                {b.expiryDate && (
                                  <p className={`font-bold ${isExpired ? 'text-red-600' : isExpiringSoon ? 'text-amber-600' : 'text-gray-500'}`}>
                                    {isExpired ? '⚠️ ' : isExpiringSoon ? '⏰ ' : 'Exp: '}
                                    {new Date(b.expiryDate).toLocaleDateString('id-ID')}
                                  </p>
                                )}
                              </div>
                            </div>

                            <div className="pt-1 space-y-1.5">
                              {quickExp?.batchId === b.id ? (
                                <div className="flex items-center gap-1.5">
                                  <input
                                    type="date"
                                    className="flex-1 text-xs border border-amber-300 rounded-xl px-2.5 py-1.5 bg-white font-bold focus:outline-none focus:ring-2 focus:ring-amber-500"
                                    value={quickExp!.value}
                                    onChange={e => setQuickExp(q => q ? { ...q, value: e.target.value } : null)}
                                  />
                                  <button
                                    type="button"
                                    disabled={saving}
                                    onClick={() => handleSaveQuickExp(b.product.id, quickExp!.value)}
                                    className="px-2.5 py-1.5 bg-amber-600 text-white rounded-xl text-xs font-bold hover:bg-amber-700 disabled:opacity-50"
                                  >Simpan</button>
                                  <button
                                    type="button"
                                    onClick={() => setQuickExp(null)}
                                    className="px-2 py-1.5 bg-gray-200 text-gray-700 rounded-xl text-xs font-bold"
                                  >Batal</button>
                                </div>
                              ) : quickAdjust?.batchId === b.id ? (
                                <div className="flex items-center gap-1.5">
                                  <input
                                    type="number"
                                    className="flex-1 text-center text-sm border border-blue-300 rounded-xl px-2 py-1.5 focus:outline-none focus:ring-2 focus:ring-blue-500 font-bold"
                                    value={quickAdjust!.value}
                                    onChange={e => setQuickAdjust(q => q ? { ...q, value: e.target.value } : null)}
                                    placeholder="Tambah/kurang (±qty)"
                                    autoFocus
                                  />
                                  <button
                                    onClick={async () => {
                                      const qty = Number(quickAdjust!.value);
                                      if (!qty || isNaN(qty)) { setQuickAdjust(null); return; }
                                      if (qty < 0 && Math.abs(qty) > b.quantity) {
                                        notify.error(`Pengurangan (${Math.abs(qty)}) melebihi stok batch (${b.quantity} ${b.product.unit})!`);
                                        return;
                                      }
                                      setSaving(true);
                                      const result = await adjustStock({
                                        productId: b.product.id,
                                        warehouseId: b.warehouseId,
                                        quantity: qty,
                                        notes: `Quick Adjust dari Inventori (${qty >= 0 ? '+' : ''}${qty} ${b.product.unit})`
                                      });
                                      setSaving(false);
                                      if (result.success) {
                                        notify.success('Stok berhasil diperbarui');
                                        setQuickAdjust(null);
                                        await load();
                                      } else {
                                        notify.error(result.error || 'Gagal');
                                      }
                                    }}
                                    disabled={saving}
                                    className="px-3 py-1.5 bg-blue-600 text-white rounded-xl text-xs font-bold hover:bg-blue-700 disabled:opacity-50"
                                  >Simpan</button>
                                  <button onClick={() => setQuickAdjust(null)} className="px-2.5 py-1.5 bg-gray-200 text-gray-700 rounded-xl text-xs font-bold">Batal</button>
                                </div>
                              ) : (
                                <div className="grid grid-cols-2 gap-1.5">
                                  <button
                                    type="button"
                                    onClick={() => setQuickAdjust({ batchId: b.id, value: '' })}
                                    className="py-2 bg-blue-50 text-blue-700 border border-blue-200 rounded-xl text-xs font-bold hover:bg-blue-600 hover:text-white transition-all"
                                  >
                                    ± Adjust Stok
                                  </button>
                                  <button
                                    type="button"
                                    onClick={() => setQuickExp({
                                      batchId: b.id,
                                      productId: b.product.id,
                                      value: b.expiryDate ? new Date(b.expiryDate).toISOString().slice(0, 10) : '',
                                    })}
                                    className="py-2 bg-amber-50 text-amber-800 border border-amber-200 rounded-xl text-xs font-bold hover:bg-amber-600 hover:text-white transition-all flex items-center justify-center gap-1"
                                  >
                                    <Calendar size={12} /> {b.expiryDate ? 'Edit Exp' : 'Set Exp'}
                                  </button>
                                </div>
                              )}
                            </div>
                          </div>
                        );
                      })}
                    </div>

                    {/* Desktop Table View */}
                    <div className="hidden md:block overflow-x-auto">
                      <table className="w-full text-sm">
                      <thead><tr className="bg-gray-50 text-xs font-bold text-gray-500 uppercase">
                        <th className="text-left p-3">Produk</th>
                        <th className="text-center p-3">Status Produk</th>
                        <th className="text-left p-3">Gudang</th>
                        <th className="text-left p-3">No. Batch</th>
                        <th className="text-center p-3">Qty</th>
                        <th className="text-right p-3">Harga Modal</th>
                        <th className="text-left p-3">Expired</th>
                        <th className="text-center p-3">Aksi</th>
                      </tr></thead>
                      <tbody className="divide-y divide-gray-50">
                        {filteredBatches.length === 0 ? (
                          <tr><td colSpan={8} className="text-center py-8 text-gray-400 text-sm">Tidak ada data batch</td></tr>
                        ) : paginatedBatches.map(b => {
                          const isExpiringSoon = b.expiryDate && msUntilExpiry(b.expiryDate) < EXPIRY_SOON_MS;
                          const isExpired = b.expiryDate && new Date(b.expiryDate) < new Date();
                          const isActive = b.product?.isActive !== false;
                          return (
                            <tr key={b.id} className={`hover:bg-gray-50 transition-colors ${
                              !isActive ? 'bg-gray-50/70 text-gray-500' :
                              isExpired ? 'bg-red-50' :
                              isExpiringSoon ? 'bg-amber-50' : ''
                            }`}>
                              <td className="p-3">
                                <p className={`font-bold ${isActive ? 'text-gray-800' : 'text-gray-500 line-through'}`}>{b.product.name}</p>
                                <p className="text-xs text-gray-400 font-mono">{b.product.sku}</p>
                              </td>
                              <td className="p-3 text-center">
                                <span className={`inline-flex items-center gap-1 px-2.5 py-1 rounded-full text-xs font-bold ${
                                  isActive
                                    ? 'bg-emerald-100 text-emerald-800 border border-emerald-200'
                                    : 'bg-gray-100 text-gray-600 border border-gray-300'
                                }`}>
                                  {isActive ? <CheckCircle size={11} /> : <Ban size={11} />}
                                  {isActive ? 'Aktif' : 'Tidak Aktif'}
                                </span>
                              </td>
                              <td className="p-3 text-gray-600">{b.warehouse.name}</td>
                              <td className="p-3 font-mono text-xs text-gray-600">{b.batchNumber}</td>
                              <td className="p-3 text-center">
                                <div className="flex flex-col items-center gap-0.5">
                                  <span className={`px-3 py-1 rounded-lg text-xs font-bold ${
                                    !isActive ? 'bg-gray-200 text-gray-600' :
                                    b.quantity < 5 ? 'bg-red-100 text-red-700' :
                                    b.quantity < 10 ? 'bg-amber-100 text-amber-700' :
                                    'bg-emerald-100 text-emerald-700'
                                  }`}>
                                    {b.quantity} {b.product.unit}
                                  </span>
                                  <StockUnitDisplay stock={b.quantity} units={b.product.units} />
                                </div>
                              </td>
                              <td className="p-3 text-xs text-right">
                                {b.incomingPrice || b.product?.costPrice ? (
                                  <span className="font-bold text-gray-700">{new Intl.NumberFormat('id-ID', { style: 'currency', currency: 'IDR', maximumFractionDigits: 0 }).format(b.incomingPrice || b.product?.costPrice || 0)}</span>
                                ) : <span className="text-gray-400">—</span>}
                              </td>
                              <td className="p-3 text-xs">
                                {quickExp?.batchId === b.id ? (
                                  <div className="flex items-center gap-1">
                                    <input
                                      type="date"
                                      className="text-xs border border-amber-300 rounded-lg px-1.5 py-1 bg-white font-bold focus:outline-none focus:ring-2 focus:ring-amber-500"
                                      value={quickExp!.value}
                                      onChange={e => setQuickExp(q => q ? { ...q, value: e.target.value } : null)}
                                    />
                                    <button
                                      type="button"
                                      disabled={saving}
                                      onClick={() => handleSaveQuickExp(b.product.id, quickExp!.value)}
                                      className="w-6 h-6 bg-amber-600 text-white rounded-lg flex items-center justify-center hover:bg-amber-700 text-xs font-bold disabled:opacity-50"
                                      title="Simpan Expired"
                                    >✓</button>
                                    <button
                                      type="button"
                                      onClick={() => setQuickExp(null)}
                                      className="w-6 h-6 bg-gray-200 text-gray-600 rounded-lg flex items-center justify-center hover:bg-gray-300 text-xs"
                                      title="Batal"
                                    >✕</button>
                                  </div>
                                ) : (
                                  <button
                                    type="button"
                                    onClick={() => setQuickExp({
                                      batchId: b.id,
                                      productId: b.product.id,
                                      value: b.expiryDate ? new Date(b.expiryDate).toISOString().slice(0, 10) : '',
                                    })}
                                    className="inline-flex items-center gap-1 px-2 py-1 rounded-lg hover:bg-amber-50 border border-transparent hover:border-amber-200 transition-colors"
                                    title="Klik untuk edit cepat tanggal expired"
                                  >
                                    {b.expiryDate ? (
                                      <span className={`font-bold ${isExpired ? 'text-red-600' : isExpiringSoon ? 'text-amber-600' : 'text-gray-600'}`}>
                                        {isExpired ? '⚠️ ' : isExpiringSoon ? '⏰ ' : ''}
                                        {new Date(b.expiryDate).toLocaleDateString('id-ID')}
                                      </span>
                                    ) : (
                                      <span className="text-amber-700 font-semibold">+ Set Exp</span>
                                    )}
                                    <Calendar size={11} className="text-amber-600 opacity-75" />
                                  </button>
                                )}
                              </td>
                              <td className="p-3 text-center">
                                {quickAdjust?.batchId === b.id ? (
                                  <div className="flex items-center gap-1 justify-center">
                                    <input
                                      type="number"
                                      className="w-16 text-center text-xs border border-blue-300 rounded-lg px-1 py-1 focus:outline-none focus:ring-2 focus:ring-blue-500 font-bold"
                                      value={quickAdjust!.value}
                                      onChange={e => setQuickAdjust(q => q ? { ...q, value: e.target.value } : null)}
                                      placeholder="±"
                                      autoFocus
                                    />
                                    <button
                                      onClick={async () => {
                                        const qty = Number(quickAdjust!.value);
                                        if (!qty || isNaN(qty)) { setQuickAdjust(null); return; }
                                        // 🛑 Validasi ketat: Cegah minus melebihi stok batch!
                                        if (qty < 0 && Math.abs(qty) > b.quantity) {
                                          notify.error(`Pengurangan (${Math.abs(qty)}) melebihi stok batch (${b.quantity} ${b.product.unit})!`);
                                          return;
                                        }
                                        setSaving(true);
                                        const result = await adjustStock({
                                          productId: b.product.id,
                                          warehouseId: b.warehouseId,
                                          quantity: qty,
                                          notes: `Quick Adjust dari Inventori (${qty >= 0 ? '+' : ''}${qty} ${b.product.unit})`
                                        });
                                        setSaving(false);
                                        if (result.success) {
                                          notify.success('Stok berhasil diperbarui');
                                          setQuickAdjust(null);
                                          await load();
                                        } else {
                                          notify.error(result.error || 'Gagal');
                                        }
                                      }}
                                      disabled={saving}
                                      className="w-6 h-6 bg-blue-600 text-white rounded-lg flex items-center justify-center hover:bg-blue-700 text-xs font-bold disabled:opacity-50"
                                    >✓</button>
                                    <button onClick={() => setQuickAdjust(null)} className="w-6 h-6 bg-gray-200 text-gray-600 rounded-lg flex items-center justify-center hover:bg-gray-300 text-xs">✕</button>
                                  </div>
                                ) : (
                                  <button
                                    onClick={() => setQuickAdjust({ batchId: b.id, value: '' })}
                                    className="px-2 py-1 bg-blue-50 text-blue-600 border border-blue-100 rounded-lg text-xs font-bold hover:bg-blue-600 hover:text-white transition-all"
                                    title="Sesuaikan stok batch ini"
                                  >
                                    ± Adjust
                                  </button>
                                )}
                              </td>
                            </tr>
                          );
                        })}
                      </tbody>
                    </table>
                    </div>

                    {/* Pagination Footer */}
                    {totalPages > 1 && (
                      <div className="flex flex-col sm:flex-row items-center justify-between gap-3 p-4 border-t border-gray-100 text-xs bg-gray-50/50">
                        <div className="flex items-center gap-3 text-gray-600 font-medium">
                          <span>
                            Menampilkan {(currentPage - 1) * itemsPerPage + 1} -{' '}
                            {Math.min(currentPage * itemsPerPage, filteredBatches.length)} dari {filteredBatches.length} batch
                          </span>
                          <div className="flex items-center gap-1.5">
                            <span className="text-gray-400">| Per hal:</span>
                            <select
                              value={itemsPerPage}
                              onChange={(e) => {
                                setItemsPerPage(Number(e.target.value));
                                setCurrentPage(1);
                              }}
                              className="border border-gray-200 rounded-lg px-2 py-1 text-xs bg-white font-bold text-gray-700"
                            >
                              <option value={25}>25</option>
                              <option value={50}>50</option>
                              <option value={100}>100</option>
                              <option value={200}>200</option>
                            </select>
                          </div>
                        </div>

                        <div className="flex items-center gap-1.5">
                          <button
                            disabled={currentPage <= 1}
                            onClick={() => setCurrentPage((p) => Math.max(1, p - 1))}
                            className="px-3 py-1.5 rounded-lg border border-gray-200 bg-white text-gray-700 disabled:opacity-40 hover:bg-gray-100 font-bold shadow-sm transition-all"
                          >
                            Prev
                          </button>
                          <span className="px-3 py-1.5 font-bold text-gray-800 bg-white border border-gray-200 rounded-lg shadow-sm">
                            {currentPage} / {totalPages}
                          </span>
                          <button
                            disabled={currentPage >= totalPages}
                            onClick={() => setCurrentPage((p) => Math.min(totalPages, p + 1))}
                            className="px-3 py-1.5 rounded-lg border border-gray-200 bg-white text-gray-700 disabled:opacity-40 hover:bg-gray-100 font-bold shadow-sm transition-all"
                          >
                            Next
                          </button>
                        </div>
                      </div>
                    )}
                  </>
                )}

                {/* Low Stock Tab */}
                {tab === 'lowstock' && (
                  <div className="space-y-3">
                    {filteredLowStock.length === 0 ? (
                      <div className="text-center py-8">
                        <Package size={40} className="mx-auto text-gray-300 mb-2" />
                        <p className="text-gray-400 text-sm">Tidak ada produk stok rendah sesuai filter</p>
                      </div>
                    ) : filteredLowStock.map((p: any) => {
                      const isActive = p.isActive !== false;
                      return (
                        <div key={p.id} className={`flex items-center justify-between p-3.5 rounded-xl border ${
                          isActive ? 'bg-red-50 border-red-100' : 'bg-gray-100 border-gray-200 opacity-80'
                        }`}>
                          <div>
                            <div className="flex items-center gap-2">
                              <p className={`font-bold text-sm ${isActive ? 'text-gray-800' : 'text-gray-600 line-through'}`}>{p.name}</p>
                              <span className={`px-2 py-0.5 rounded-full text-xs font-bold ${
                                isActive ? 'bg-emerald-100 text-emerald-800' : 'bg-gray-200 text-gray-600'
                              }`}>
                                {isActive ? 'Aktif' : 'Tidak Aktif'}
                              </span>
                            </div>
                            <p className="text-xs text-gray-500 font-mono mt-0.5">{p.sku} · {p.category?.name}</p>
                          </div>
                          <div className="text-right">
                            <p className={`text-lg font-black ${isActive ? 'text-red-600' : 'text-gray-600'}`}>{p.stock}</p>
                            <p className="text-xs text-gray-500 font-medium">{p.unit} tersisa</p>
                            <StockUnitDisplay stock={p.stock} units={p.units} />
                          </div>
                        </div>
                      );
                    })}
                  </div>
                )}

                {/* Movements Tab */}
                {tab === 'movements' && (
                  <>
                    {/* Mobile Card View */}
                    <div className="md:hidden space-y-2.5">
                      {filteredMovements.length === 0 ? (
                        <div className="text-center py-8 text-gray-400 text-sm">Tidak ada pergerakan stok</div>
                      ) : filteredMovements.map((m: any) => {
                        const isIn = m.type === 'IN' || m.type === 'MASUK';
                        const isOut = m.type === 'OUT' || m.type === 'KELUAR';
                        return (
                          <div key={m.id} className="rounded-2xl border border-gray-200 bg-white p-3.5 space-y-1.5">
                            <div className="flex items-start justify-between gap-2">
                              <div className="min-w-0">
                                <p className="font-bold text-sm text-gray-900">{m.product.name}</p>
                                <p className="text-xs text-gray-400 font-mono truncate">{m.batch.batchNumber} · {m.warehouse.name}</p>
                              </div>
                              <span className={`px-2 py-0.5 rounded-lg text-xs font-bold inline-flex items-center gap-1 shrink-0 ${
                                isIn ? 'bg-emerald-100 text-emerald-700' :
                                isOut ? 'bg-red-100 text-red-600' :
                                'bg-blue-100 text-blue-700'
                              }`}>
                                {isIn ? <ArrowDown size={10} /> : isOut ? <ArrowUp size={10} /> : null}
                                {isIn ? 'MASUK' : isOut ? 'KELUAR' : m.type}
                              </span>
                            </div>
                            <div className="flex items-center justify-between text-xs text-gray-500 pt-1 border-t border-gray-100">
                              <span>Qty: <strong className="text-gray-900">{Math.abs(m.quantity)}</strong> · {m.reference || '—'}</span>
                              <span>{new Date(m.createdAt).toLocaleDateString('id-ID')}</span>
                            </div>
                          </div>
                        );
                      })}
                    </div>

                    {/* Desktop Table View */}
                    <div className="hidden md:block overflow-x-auto">
                      <table className="w-full text-sm">
                        <thead><tr className="bg-gray-50 text-xs font-bold text-gray-500 uppercase">
                          <th className="text-left p-3">Produk</th>
                          <th className="text-left p-3">Gudang</th>
                          <th className="text-center p-3">Tipe</th>
                          <th className="text-center p-3">Qty</th>
                          <th className="text-left p-3">Referensi</th>
                          <th className="text-left p-3">Tanggal</th>
                        </tr></thead>
                        <tbody className="divide-y divide-gray-50">
                          {filteredMovements.length === 0 ? (
                            <tr><td colSpan={6} className="text-center py-8 text-gray-400 text-sm">Tidak ada pergerakan stok</td></tr>
                          ) : filteredMovements.map((m: any) => (
                            <tr key={m.id} className="hover:bg-gray-50 transition-colors">
                              <td className="p-3">
                                <p className="font-bold text-gray-800">{m.product.name}</p>
                                <p className="text-xs text-gray-400 font-mono">{m.batch.batchNumber}</p>
                              </td>
                              <td className="p-3 text-gray-600 text-xs">{m.warehouse.name}</td>
                              <td className="p-3 text-center">
                                <span className={`px-2 py-0.5 rounded-lg text-xs font-bold inline-flex items-center gap-1 ${
                                  (m.type === 'IN' || m.type === 'MASUK') ? 'bg-emerald-100 text-emerald-700' :
                                  (m.type === 'OUT' || m.type === 'KELUAR') ? 'bg-red-100 text-red-600' :
                                  'bg-blue-100 text-blue-700'
                                }`}>
                                  {(m.type === 'IN' || m.type === 'MASUK') ? <ArrowDown size={10} /> : (m.type === 'OUT' || m.type === 'KELUAR') ? <ArrowUp size={10} /> : null}
                                  {(m.type === 'IN' || m.type === 'MASUK') ? 'MASUK' : (m.type === 'OUT' || m.type === 'KELUAR') ? 'KELUAR' : m.type}
                                </span>
                              </td>
                              <td className="p-3 text-center font-bold text-gray-800">{Math.abs(m.quantity)}</td>
                              <td className="p-3 text-xs text-gray-500">{m.reference || '—'}</td>
                              <td className="p-3 text-xs text-gray-500">{new Date(m.createdAt).toLocaleDateString('id-ID')}</td>
                            </tr>
                          ))}
                        </tbody>
                      </table>
                    </div>
                  </>
                )}
              </>
            )}
          </div>
        </div>
      </div>

      {/* Adjust Stock Modal with Safety Locks & Opname Mode */}
      {adjustModal && (() => {
        const selectedProd = products.find(p => p.id === adjustForm.productId);
        const raw = selectedProd?.raw_data || {};
        const stockMap = raw.stockByWarehouse || { 'gudang-utama': selectedProd?.stock || 0 };
        const curWhStock = Number(stockMap[adjustForm.warehouseId] ?? (adjustForm.warehouseId === 'gudang-utama' ? (selectedProd?.stock || 0) : 0));
        const unit = selectedProd?.unit || raw.unit || 'pcs';

        let deltaPreview = 0;
        if (adjustMode === 'SET') {
          const target = targetStockInput === '' ? curWhStock : Number(targetStockInput);
          deltaPreview = target - curWhStock;
        } else {
          deltaPreview = adjustForm.quantity === '' ? 0 : Number(adjustForm.quantity);
        }
        const nextWhStockPreview = curWhStock + deltaPreview;
        const isNegativeError = nextWhStockPreview < 0;

        return (
          <div className="fixed inset-0 z-50 flex items-center justify-center p-4">
            <div className="absolute inset-0 bg-black/40 backdrop-blur-sm" onClick={() => setAdjustModal(false)} />
            <div className="relative bg-white rounded-2xl shadow-2xl w-full max-w-lg p-6 space-y-4">
              <div className="flex items-center justify-between pb-2 border-b border-gray-100">
                <div>
                  <h2 className="text-lg font-black text-gray-900">Penyesuaian Stok (Anti-Minus)</h2>
                  <p className="text-xs text-gray-400">Pastikan stok keluar tidak melebihi stok yang ada di gudang</p>
                </div>
                <button onClick={() => setAdjustModal(false)} className="p-1.5 rounded-lg hover:bg-gray-100 text-gray-400">✕</button>
              </div>

              {/* Mode Selector */}
              <div className="grid grid-cols-2 gap-2 p-1 bg-gray-100 rounded-xl">
                <button
                  type="button"
                  onClick={() => setAdjustMode('SET')}
                  className={`py-2 px-3 rounded-lg text-xs font-black transition-all ${
                    adjustMode === 'SET'
                      ? 'bg-white text-blue-700 shadow-sm'
                      : 'text-gray-500 hover:text-gray-800'
                  }`}
                >
                  1. Set Stok Fisik (Opname)
                </button>
                <button
                  type="button"
                  onClick={() => setAdjustMode('DELTA')}
                  className={`py-2 px-3 rounded-lg text-xs font-black transition-all ${
                    adjustMode === 'DELTA'
                      ? 'bg-white text-blue-700 shadow-sm'
                      : 'text-gray-500 hover:text-gray-800'
                  }`}
                >
                  2. Tambah / Kurang (±)
                </button>
              </div>

              <div className="space-y-3">
                <div>
                  <label className="block text-xs font-bold text-gray-700 mb-1">Pilih Produk *</label>
                  <select
                    value={adjustForm.productId}
                    onChange={e => setAdjustForm(p => ({ ...p, productId: e.target.value }))}
                    className="w-full px-3 py-2.5 text-sm border border-gray-200 rounded-xl bg-gray-50 focus:outline-none focus:ring-2 focus:ring-blue-500"
                  >
                    <option value="">-- Pilih Produk --</option>
                    <optgroup label="Produk Aktif">
                      {products.filter((p: any) => p.isActive !== false).map((p: any) => (
                        <option key={p.id} value={p.id}>{p.name} (Total: {p.stock} {p.unit || 'pcs'})</option>
                      ))}
                    </optgroup>
                    <optgroup label="Produk Tidak Aktif">
                      {products.filter((p: any) => p.isActive === false).map((p: any) => (
                        <option key={p.id} value={p.id}>[Tidak Aktif] {p.name}</option>
                      ))}
                    </optgroup>
                  </select>
                </div>

                <div>
                  <label className="block text-xs font-bold text-gray-700 mb-1">Gudang Penyimpanan *</label>
                  <select
                    value={adjustForm.warehouseId}
                    onChange={e => setAdjustForm(p => ({ ...p, warehouseId: e.target.value }))}
                    className="w-full px-3 py-2.5 text-sm border border-gray-200 rounded-xl bg-gray-50 focus:outline-none focus:ring-2 focus:ring-blue-500"
                  >
                    <option value="">-- Pilih Gudang --</option>
                    {warehouses.map((w: any) => <option key={w.id} value={w.id}>{w.name}</option>)}
                  </select>
                </div>

                {/* Info Stok Gudang Terpilih */}
                {adjustForm.productId && adjustForm.warehouseId && (
                  <div className="p-3 bg-blue-50/70 border border-blue-100 rounded-xl flex items-center justify-between text-xs">
                    <span className="text-blue-700 font-bold">Stok Saat Ini di Gudang Ini:</span>
                    <span className="font-black text-blue-900 text-sm">{curWhStock} {unit}</span>
                  </div>
                )}

                {/* Input Sesuai Mode */}
                {adjustMode === 'SET' ? (
                  <div>
                    <label className="block text-xs font-bold text-gray-700 mb-1">
                      Jumlah Stok Fisik Riil yang Ditemukan *
                    </label>
                    <input
                      type="number"
                      min="0"
                      value={targetStockInput}
                      onChange={e => setTargetStockInput(e.target.value)}
                      placeholder={`Ketik jumlah stok fisik riil (${curWhStock})`}
                      className="w-full px-3 py-2.5 text-sm border border-gray-200 rounded-xl bg-gray-50 focus:outline-none focus:ring-2 focus:ring-blue-500 font-bold"
                    />
                    <span className="text-[10px] text-gray-400 mt-1 block">
                      Sistem akan otomatis menghitung selisih (kurang/tambah) dari stok sistem ({curWhStock} {unit}).
                    </span>
                  </div>
                ) : (
                  <div>
                    <label className="block text-xs font-bold text-gray-700 mb-1">
                      Jumlah Perubahan (Positif = Tambah, Negatif = Kurangi) *
                    </label>
                    <input
                      type="number"
                      value={adjustForm.quantity}
                      onChange={e => setAdjustForm(p => ({ ...p, quantity: e.target.value }))}
                      placeholder="Contoh: 10 untuk tambah, atau -5 untuk kurangi"
                      className="w-full px-3 py-2.5 text-sm border border-gray-200 rounded-xl bg-gray-50 focus:outline-none focus:ring-2 focus:ring-blue-500 font-bold"
                    />
                    <span className="text-[10px] text-gray-400 mt-1 block">
                      Maksimal pengurangan dari gudang ini adalah <strong>-{curWhStock} {unit}</strong>.
                    </span>
                  </div>
                )}

                {/* Live Preview Box */}
                {adjustForm.productId && adjustForm.warehouseId && (
                  <div className={`p-3.5 rounded-xl border text-xs space-y-1.5 ${
                    isNegativeError
                      ? 'bg-rose-50 border-rose-200 text-rose-800'
                      : 'bg-emerald-50/70 border-emerald-200 text-emerald-900'
                  }`}>
                    <div className="flex justify-between items-center font-bold">
                      <span>Simulasi Stok Akhir:</span>
                      <span className="font-mono text-sm">
                        {curWhStock} {deltaPreview >= 0 ? `+ ${deltaPreview}` : `- ${Math.abs(deltaPreview)}`} = <strong className={isNegativeError ? 'text-rose-600' : 'text-emerald-700'}>{nextWhStockPreview} {unit}</strong>
                      </span>
                    </div>
                    {isNegativeError && (
                      <p className="text-[11px] font-black text-rose-600 flex items-center gap-1">
                        ⚠️ Pengurangan melebihi stok yang ada! Stok akhir tidak boleh bernilai negatif.
                      </p>
                    )}
                  </div>
                )}

                <div>
                  <label className="block text-xs font-bold text-gray-700 mb-1">Catatan / Alasan Penyesuaian</label>
                  <input
                    value={adjustForm.notes}
                    onChange={e => setAdjustForm(p => ({ ...p, notes: e.target.value }))}
                    placeholder="Contoh: Barang rusak saat display, penyesuaian opname..."
                    className="w-full px-3 py-2.5 text-sm border border-gray-200 rounded-xl bg-gray-50 focus:outline-none focus:ring-2 focus:ring-blue-500"
                  />
                </div>
              </div>

              <div className="flex gap-3 mt-5 pt-2">
                <button
                  type="button"
                  onClick={() => setAdjustModal(false)}
                  className="flex-1 py-2.5 rounded-xl border border-gray-200 text-sm font-bold text-gray-600 hover:bg-gray-50 transition-colors"
                >
                  Batal
                </button>
                <button
                  type="button"
                  onClick={handleAdjust}
                  disabled={saving || isNegativeError || !adjustForm.productId || !adjustForm.warehouseId}
                  className="flex-1 py-2.5 rounded-xl bg-blue-600 text-white text-sm font-bold hover:bg-blue-700 disabled:opacity-40 disabled:cursor-not-allowed transition-all shadow-md shadow-blue-500/20"
                >
                  {saving ? 'Memproses...' : 'Terapkan Penyesuaian'}
                </button>
              </div>
            </div>
          </div>
        );
      })()}

      {/* Kalkulator & Skema HPP Modal Modal */}
      <HppCalculatorModal
        isOpen={hppModalOpen}
        onClose={() => setHppModalOpen(false)}
        products={products.map((p: any) => ({
          id: p.id,
          name: p.name,
          sku: p.sku,
          unit: p.unit,
          stock: p.stock,
          costPrice: Number(p.cost_price ?? p.raw_data?.Modal ?? 0),
          price: Number(p.price ?? p.raw_data?.Ecer ?? 0),
        }))}
        onProductUpdated={load}
      />

      <CameraBarcodeScannerModal
        isOpen={scannerOpen}
        onClose={() => setScannerOpen(false)}
        onScan={(code) => {
          setScannerOpen(false);
          setSearch(code.trim());
          notify.success(`Barcode dipindai: ${code.trim()}`);
        }}
        title="Scan Barcode Produk"
        description="Arahkan kamera ke barcode produk untuk mencari batch/stok"
      />
    </>
  );
}

