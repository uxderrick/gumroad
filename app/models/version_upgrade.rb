# frozen_string_literal: true

class VersionUpgrade < ApplicationRecord
  belongs_to :source_purchase, class_name: "Purchase"
  belongs_to :purchase
  belongs_to :source_variant, class_name: "Variant"
  belongs_to :target_variant, class_name: "Variant"

  validates :credit_cents, numericality: { only_integer: true, greater_than: 0 }
  validate :consistent_payments, on: :create
  validate :release_after_refund, if: :will_save_change_to_released_at?
  attr_readonly :source_purchase_id, :purchase_id, :source_variant_id, :target_variant_id, :credit_cents

  scope :paid, -> { where(purchase_id: Purchase.unscoped.paid.select(:id)) }

  # Only credit-funded purchases are linked. A cheaper standalone sale starts a new history.
  def self.payments_for(buyer:, purchase:)
    return [] unless buyer&.persisted? && purchase.persisted? && purchase.purchaser_id == buyer.id
    return [] if credit_in_use?(purchase.id)

    payments = []
    current = purchase
    loop do
      return [] unless eligible_payment?(current, buyer, purchase.link)
      payments << current
      upgrade = find_by(purchase_id: current.id)
      break unless upgrade
      return [] if upgrade.released_at? || !upgrade.matches_versions?
      current = upgrade.source_purchase
      return [] if current.nil? || payments.include?(current)
    end

    payments.reverse
  end

  def self.eligible_payment?(payment, buyer, product)
    return false unless payment.link_id == product.id && payment.seller_id == product.user_id
    return false unless payment[:displayed_price_currency_type] == product.price_currency_type
    return false if payment.quantity != 1 || payment.subscription_id || payment.preorder_id || payment.is_installment_payment?
    return false if payment.is_rental? || payment.is_bundle_product_purchase? || payment.is_gift_receiver_purchase?
    return false if payment.stripe_partially_refunded? || payment.is_test_purchase?

    buyer.purchases.for_library.exists?(payment.id)
  end
  private_class_method :eligible_payment?

  # A refund can fail after the processor reported success. Never spend its source twice.
  def self.credit_in_use?(source_id)
    where(released_at: nil).or(paid).exists?(source_purchase_id: source_id)
  end

  def self.refund_payments!(purchase:, payment_ids:, refunding_user_id:, amount:)
    history = payments_for(buyer: purchase.purchaser, purchase:).reverse
    selected = payment_ids.is_a?(Array) ? history.take(payment_ids.size) : []
    unless history.size > 1 && amount.blank? && selected.any? && selected.map(&:external_id) == payment_ids &&
           selected.none?(&:paypal_refund_expired?)
      purchase.errors.add(:base, "Review the latest upgrade payments before refunding.")
      return false
    end

    # Commit each refund independently. A later failure cannot undo money already returned.
    selected.each_with_index do |payment, index|
      unless payment.refund!(refunding_user_id:)
        if index.positive?
          purchase.errors.add(:base, "#{index} #{'payment'.pluralize(index)} refunded. #{payment.errors.full_messages.to_sentence}")
        end
        return false
      end
      if payment.refunds.effective.where.not(status: Refund::SETTLED_STATUSES).exists? || !payment.stripe_refunded?
        purchase.errors.add(:base, "Refund pending. No earlier payments were refunded.")
        return false
      end
    end
    true
  end

  def self.release_refunded_payment(purchase_id)
    upgrade = find_by(purchase_id:, released_at: nil)
    return unless upgrade && upgrade.purchase.stripe_refunded?
    return if exists?(active_source_id: purchase_id)
    return if upgrade.purchase.refunds.effective.where.not(status: Refund::SETTLED_STATUSES).exists?

    upgrade.update!(released_at: Time.current)
  end

  def self.credit_for(payments)
    payments.sum { |payment| payment.displayed_price_cents.to_i - payment.tip&.value_cents.to_i }
  end

  def matches_versions?
    purchase&.variant_attribute_ids == [target_variant_id] && source_purchase&.variant_attribute_ids == [source_variant_id]
  end

  private
    def release_after_refund
      return if persisted? && released_at && purchase.reload.stripe_refunded? && !self.class.exists?(active_source_id: purchase_id)

      errors.add(:released_at, "requires a full refund of the latest upgrade")
    end

    def consistent_payments
      return unless source_purchase && purchase && source_variant && target_variant

      history = self.class.payments_for(buyer: purchase.purchaser, purchase: source_purchase)
      unless history.present? && self.class.credit_for(history) == credit_cents &&
             purchase[:displayed_price_currency_type] == source_purchase[:displayed_price_currency_type] &&
             source_purchase.link == purchase.link && source_variant.link == purchase.link && target_variant.link == purchase.link &&
             matches_versions? && target_variant.price_difference_cents.to_i > source_variant.price_difference_cents.to_i
        errors.add(:base, "The selected purchase cannot fund this upgrade.")
      end
    end
end
