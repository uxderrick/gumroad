// @vitest-environment happy-dom
import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import * as React from "react";
import { afterEach, expect, it, vi } from "vitest";

import { refund } from "$app/data/customers";

import { VersionUpgradeRefund } from "$app/components/Audience/VersionUpgradeRefund";

vi.mock("$app/data/customers", () => ({ refund: vi.fn() }));
vi.mock("$app/components/server-components/Alert", () => ({ showAlert: vi.fn() }));
vi.mock("$app/components/Modal", () => ({
  Modal: ({ open, children, footer }: { open: boolean; children: React.ReactNode; footer: React.ReactNode }) =>
    open ? (
      <div role="dialog">
        {children}
        {footer}
      </div>
    ) : null,
}));

afterEach(() => {
  cleanup();
  vi.clearAllMocks();
});

it.each([800, 500])("refunds only the two upgrades when keeping Essential (paid %i cents)", async (paid) => {
  const payments = ["Ultimate", "Professional", "Essential"].map((version, index) => ({
    id: String(index),
    version,
    cents: index === 0 ? 1000 : index === 1 ? 1500 - paid : paid,
    currency: "usd" as const,
    refund_totals: [{ currency: "usd" as const, cents: index === 0 ? 1000 : index === 1 ? 2500 - paid : 2500 }],
    expired: false,
  }));
  const done = vi.fn();
  render(<VersionUpgradeRefund payments={payments} product="Pack" showRefundFeeNotice={false} onRefund={done} />);
  const review = screen.getByRole("button", { name: "Refund upgrade" });
  expect(screen.getByRole("group", { name: "What should the buyer keep?" })).toBeTruthy();
  expect(review).toHaveProperty("disabled", true);
  fireEvent.click(screen.getByText("Keep Professional"));
  expect(screen.queryByRole("dialog")).toBeNull();
  fireEvent.click(review);
  expect(screen.getByText("The buyer will keep Professional.")).toBeTruthy();
  expect(screen.getByText("Refund $10")).toBeTruthy();
  fireEvent.click(screen.getByText("Cancel"));
  expect(screen.queryByRole("dialog")).toBeNull();
  expect(screen.getByRole("radio", { name: /Keep Professional/u })).toHaveProperty("checked", true);
  fireEvent.click(screen.getByText("Keep Essential"));
  fireEvent.click(review);
  expect(screen.getByText("The buyer will keep Essential.")).toBeTruthy();
  expect(refund).not.toHaveBeenCalled();
  fireEvent.click(screen.getByText(`Refund $${(2500 - paid) / 100}`));
  await waitFor(() => expect(done).toHaveBeenCalledOnce());
  expect(refund).toHaveBeenCalledWith("0", ["0", "1"]);
});

it("warns about access removal and blocks refunds that include an expired payment", () => {
  const payments = [
    {
      id: "1",
      version: "Professional",
      cents: 700,
      currency: "usd" as const,
      refund_totals: [{ currency: "usd" as const, cents: 700 }],
      expired: false,
    },
    {
      id: "2",
      version: "Essential",
      cents: 800,
      currency: "usd" as const,
      refund_totals: [{ currency: "usd" as const, cents: 1500 }],
      expired: false,
    },
  ];
  const props = { product: "Pack", showRefundFeeNotice: true, onRefund: vi.fn() };
  const { rerender } = render(<VersionUpgradeRefund payments={payments} {...props} />);
  fireEvent.click(screen.getByText("Nothing (remove access)"));
  fireEvent.click(screen.getByText("Refund upgrade"));
  expect(screen.getByText("The buyer will lose access to this product.")).toBeTruthy();
  expect(screen.getByText("Refund $15")).toBeTruthy();
  fireEvent.click(screen.getByText("Cancel"));
  rerender(<VersionUpgradeRefund payments={payments.map((item, i) => ({ ...item, expired: i === 1 }))} {...props} />);
  expect(screen.getByRole("radio", { name: /Nothing/u })).toHaveProperty("disabled", true);
  expect(screen.getByText("Refund upgrade")).toHaveProperty("disabled", true);
  expect(refund).not.toHaveBeenCalled();
});
