# frozen_string_literal: true

class VersionUpgradeQuoteService
  Quote = Data.define(:variant, :price_cents, :credit_cents, :code)

  def initialize(buyer:, purchase:, code: nil)
    @buyer = buyer
    @purchase = purchase
    @product = purchase.link
    @code = code
  end

  def perform
    return [] unless eligible_product?

    payments = VersionUpgrade.payments_for(buyer: @buyer, purchase: @purchase)
    return [] if payments.empty?

    versions = @product.option_records
    owned = @purchase.variant_attributes.first if @purchase.variant_attributes.size == 1
    return [] unless owned && versions.include?(owned)

    credit = VersionUpgrade.credit_for(payments)
    return [] unless credit.positive?

    versions.filter_map do |variant|
      next if !variant.available? || variant.price_difference_cents.to_i <= owned.price_difference_cents.to_i

      price = @product.price_cents + variant.price_difference_cents.to_i
      next if credit >= price

      quote(variant, price, credit)
    end
  end

  private
    def eligible_product?
      @product.native_type == Link::NATIVE_TYPE_DIGITAL && @product.alive? && @product.published? &&
        @product.buy_price_cents.present? && !@product.is_recurring_billing? && !@product.is_bundle? &&
        !@product.is_in_preorder_state? && !@product.is_physical? && !@product.is_multiseat_license? &&
        !@product.skus_enabled? && @product.remaining_for_sale_count != 0
    end

    def quote(variant, price, credit)
      offers = BestOfferCodeService.new(product: @product, buyer: @buyer, option: variant, url_code: @code, comparison_price_cents: price)
      sale_price = offers.discounted_unit_price_cents(price)
      # A standalone sale preserves the original purchase, so prefer it on a tie.
      if sale_price <= price - credit
        Quote.new(variant:, price_cents: sale_price, credit_cents: 0, code: offers.result.fetch(:code))
      elsif price - credit >= @product.currency["min_price"]
        Quote.new(variant:, price_cents: price - credit, credit_cents: credit, code: nil)
      end
    end
end
