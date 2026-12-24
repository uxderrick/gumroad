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
      <div>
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
    expired: false,
  }));
  const done = vi.fn();
  render(<VersionUpgradeRefund payments={payments} product="Pack" showRefundFeeNotice={false} onRefund={done} />);
  fireEvent.click(screen.getByText("Refund upgrade"));
  expect(screen.getByText("Confirm refund")).toHaveProperty("disabled", true);
  fireEvent.click(screen.getByText("Keep Essential"));
  expect(refund).not.toHaveBeenCalled();
  fireEvent.click(screen.getByText(`Refund $${(2500 - paid) / 100}`));
  await waitFor(() => expect(done).toHaveBeenCalledOnce());
  expect(refund).toHaveBeenCalledWith("0", ["0", "1"]);
});
