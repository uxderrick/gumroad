import * as React from "react";

import { useProductEditContext } from "$app/components/ProductEdit/state";
import { Switch } from "$app/components/ui/Switch";

export const PaidUpgrades = () => {
  const { product, updateProduct } = useProductEditContext();
  if (product.native_type !== "digital" || product.is_multiseat_license) return null;
  const prices = new Set(product.variants.map((version) => version.price_difference_cents ?? 0));
  if (prices.size < 2 && !product.paid_version_upgrades) return null;

  return (
    <Switch
      checked={product.paid_version_upgrades ?? false}
      onChange={(event) => updateProduct({ paid_version_upgrades: event.target.checked })}
      aria-label="Allow paid upgrades"
      label={
        <>
          Allow paid upgrades
          <small className="block text-muted">
            Buyers can upgrade to a higher-priced version from their Library. What they paid counts toward the new
            price.
          </small>
        </>
      }
    />
  );
};
