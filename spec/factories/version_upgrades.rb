# frozen_string_literal: true

FactoryBot.define do
  factory :version_upgrade do
    source_variant { source_purchase.variant_attributes.sole }
    target_variant { purchase.variant_attributes.sole }
    credit_cents { VersionUpgrade.credit_for(VersionUpgrade.payments_for(buyer: purchase.purchaser, purchase: source_purchase)) }
  end
end
