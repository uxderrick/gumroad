import * as React from "react";

import { Customer, refund } from "$app/data/customers";
import { CurrencyCode, formatPriceCentsWithCurrencySymbol } from "$app/utils/currency";
import { ResponseError } from "$app/utils/request";

import { Button } from "$app/components/Button";
import { Modal } from "$app/components/Modal";
import { showAlert } from "$app/components/server-components/Alert";

type Payments = NonNullable<Customer["upgrade_payments"]>;

const total = (payments: Payments) => {
  const amounts = new Map<CurrencyCode, number>();
  for (const { currency, cents } of payments) amounts.set(currency, (amounts.get(currency) ?? 0) + cents);
  return Array.from(amounts, ([currency, cents]) =>
    formatPriceCentsWithCurrencySymbol(currency, cents, { symbolFormat: "long" }),
  ).join(" + ");
};

export const VersionUpgradeRefund = ({
  payments,
  product,
  showRefundFeeNotice,
  onRefund,
}: {
  payments: Payments;
  product: string;
  showRefundFeeNotice: boolean;
  onRefund: () => void;
}) => {
  const [count, setCount] = React.useState(0);
  const [mode, setMode] = React.useState<"select" | "confirm" | "busy">("select");
  const busy = mode === "busy";
  if (payments.length < 2) return <p>Open the latest completed upgrade to review refunds.</p>;
  const selected = payments.slice(0, count);
  const keepVersion = payments[count]?.version;
  const canRefund = selected.length > 0 && !selected.some((item) => item.expired);
  const submit = async () => {
    const latest = selected[0];
    if (!latest || !canRefund || mode !== "confirm") return;
    setMode("busy");
    try {
      await refund(
        latest.id,
        selected.map((payment) => payment.id),
      );
      showAlert("Refund issued.", "success");
      onRefund();
    } catch (error) {
      showAlert(error instanceof ResponseError ? error.message : "Check the latest sale before trying again.", "error");
    } finally {
      setMode("select");
    }
  };
  return (
    <>
      <fieldset className="mb-4 grid gap-3" disabled={mode !== "select"}>
        <legend className="mb-3 font-bold">What should the buyer keep?</legend>
        {payments.map((payment, i) => {
          const keep = payments[i + 1];
          const returned = payments.slice(0, i + 1);
          const expired = returned.some((item) => item.expired);
          return (
            <label key={payment.id} className="flex items-center gap-2">
              <input
                type="radio"
                name="refund-upgrade"
                checked={count === i + 1}
                onChange={() => setCount(i + 1)}
                disabled={expired}
              />
              <span className="grow">{keep ? `Keep ${keep.version}` : "Nothing (remove access)"}</span>
              <span>{expired ? "Refund expired" : total(returned)}</span>
            </label>
          );
        })}
      </fieldset>
      <Button className="w-full" color="primary" disabled={!canRefund || busy} onClick={() => setMode("confirm")}>
        Refund upgrade
      </Button>
      <Modal
        open={mode !== "select"}
        allowClose={!busy}
        title={`Refund ${product}`}
        onClose={() => {
          if (!busy) setMode("select");
        }}
        footer={
          <>
            <Button disabled={busy} onClick={() => setMode("select")}>
              Cancel
            </Button>
            <Button color="danger" disabled={!canRefund || busy} onClick={() => void submit()}>
              {busy ? "Refunding..." : `Refund ${total(selected)}`}
            </Button>
          </>
        }
      >
        <p>{keepVersion ? `The buyer will keep ${keepVersion}.` : "The buyer will lose access to this product."}</p>
        <section className="grid gap-2 border-t pt-4">
          <strong>Payments to refund</strong>
          {selected.map((payment) => (
            <div key={payment.id} className="flex justify-between">
              <span>{payment.version}</span>
              {total([payment])}
            </div>
          ))}
          {selected.length > 1 ? (
            <small>Payments are refunded newest first. If one fails, earlier payments stop there.</small>
          ) : null}
        </section>
        {showRefundFeeNotice ? <p className="mt-3">Gumroad does not return fees on refunded payments.</p> : null}
      </Modal>
    </>
  );
};
