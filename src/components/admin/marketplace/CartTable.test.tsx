import { render, screen, within } from '@testing-library/react';
import '@testing-library/jest-dom';
import { describe, expect, it, vi } from 'vitest';

vi.mock('lucide-react', () => ({
  Trash2: () => null,
  Plus: () => null,
  Minus: () => null,
}));

import { CartTable } from './CartTable';

describe('CartTable unit display', () => {
  it('shows configured non-carton units and uses their configured conversion', { timeout: 15000 }, () => {
    render(
      <CartTable
        cart={[
          {
            id: 'product-1',
            name: 'PRODUK TEST',
            price: 8000,
            quantity: 2,
            unit: 'RTG',
            stock: 120,
            units: [
              { code: 'PCS', contains: 1, price: 800 },
              { code: 'RTG', contains: 10, price: 8000 },
              { code: 'CTN', contains: 120, price: 96000 },
            ],
          },
        ]}
        onUpdateQty={vi.fn()}
        onSetQty={vi.fn()}
        onUpdatePrice={vi.fn()}
        onUpdateUnit={vi.fn()}
        onRemove={vi.fn()}
      />,
    );

    const [unitSelector] = screen.getAllByRole('combobox');
    expect(within(unitSelector).getAllByRole('option').map((option) => option.textContent)).toEqual([
      'PCS',
      'RTG',
      'CTN',
    ]);
    expect(screen.getAllByText('1 RTG = 10 PCS')[0]).toBeInTheDocument();
    expect(
      screen.getAllByText((_, element) => element?.textContent === 'Stok: 12 RTG (120 PCS)')[0]
    ).toBeInTheDocument();
    expect(screen.getAllByText('20')[0]).toBeInTheDocument();
  });
});
