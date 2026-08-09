import { writable } from 'svelte/store';
import { api } from '$lib/api.js';
import { config, defaultErrorMessage } from '$lib/config.js';

export const paymentMethods = {
  bankTransfer: 1,
  payfast: 2
};

/**
 *
 * @param {import('$lib/types').PaymentMethod} paymentMethod
 */
export function formatPaymentMethod(paymentMethod) {
  switch (paymentMethod) {
    case paymentMethods.bankTransfer:
      return 'Manual Bank Transfer';
    case paymentMethods.payfast:
      return 'Payfast';
  }
}

/** @type {import('$lib/types').CheckoutStoreState} */
const initialState = {
  isLoading: false,
  voucherCode: '',
  applyVoucherResult: null,
  cancelOrderResult: null,
  initiatePaymentResult: null,
  order: null,
  error: { isError: false, message: '' }
};

/**
 * Checkout state store.
 * @type {import('svelte/store').Writable<import('$lib/types').CheckoutStoreState>}
 */
export const checkoutStore = writable(initialState);

/** Checkout actions */
export const checkoutActions = {
  getOrder,
  cancelOrder,
  applyVoucher,
  initiatePayment
};

/**
 * Get an order by id.
 * @param {number} orderId
 * @param {import('$lib/types').Order|null} currentOrder
 * @returns {Promise<void>}
 */
async function getOrder(orderId, currentOrder) {
  checkoutStore.update((state) => {
    state.isLoading = true;
    state.applyVoucherResult = null;
    state.cancelOrderResult = null;
    state.initiatePaymentResult = null;
    return state;
  });
  try {
    let order = currentOrder;
    if (!order || order.id !== orderId) {
      const response = await api.get(`/orders/${orderId}`);
      if (response.status === 404) {
        order = null;
      } else if (response.ok) {
        order = await response.json();
      }
    }
    checkoutStore.update((state) => {
      state.order = order;
      state.error = { isError: false, message: '' };
      return state;
    });
  } catch (e) {
    console.error(e);
    checkoutStore.update((state) => {
      state.error = { isError: true, message: defaultErrorMessage };
      return state;
    });
  }
  checkoutStore.update((state) => {
    state.isLoading = false;
    return state;
  });
}

/**
 * Cancel an order
 * @param {number} orderId
 * @returns {Promise<void>}
 */
async function cancelOrder(orderId) {
  checkoutStore.update((state) => {
    state.isLoading = true;
    return state;
  });

  try {
    const response = await api.delete(`/orders/${orderId}`);
    const cancelOrderResult = await response.json();
    checkoutStore.update((state) => {
      state.cancelOrderResult = cancelOrderResult;
      state.order = cancelOrderResult.value;
      state.error = { isError: false, message: '' };
      return state;
    });
  } catch (e) {
    console.error(e);
    checkoutStore.update((state) => {
      state.cancelOrderResult = null;
      state.error = { isError: true, message: defaultErrorMessage };
      return state;
    });
  }
  checkoutStore.update((state) => {
    state.isLoading = false;
    return state;
  });
}

/**
 * Apply a discount voucher to an order
 * @param {number} orderId
 * @param {string|null} code
 * @returns {Promise<void>}
 */
async function applyVoucher(orderId, code) {
  checkoutStore.update((state) => {
    state.isLoading = true;
    state.applyVoucherResult = null;
    return state;
  });
  try {
    const response = await api.put(`/discount-vouchers/${code}/order/${orderId}`, {});
    const orderResult = await response.json();
    checkoutStore.update((state) => {
      if (state.order && orderResult.isSuccess) {
        state.order = orderResult.value;
      }
      state.applyVoucherResult = {
        isSuccess: orderResult.isSuccess,
        message: orderResult.message,
        value: orderResult.value?.appliedDiscounts.slice(-1)[0]
      };
      state.error = { isError: false, message: '' };
      return state;
    });
  } catch (e) {
    console.error(e);
    checkoutStore.update((state) => {
      state.applyVoucherResult = null;
      state.error = { isError: true, message: defaultErrorMessage };
      return state;
    });
  }
  checkoutStore.update((state) => {
    state.isLoading = false;
    return state;
  });
}

/**
 * In-flight or completed load of Payfast's onsite engine. Cached so a customer who cancels and
 * retries does not fetch it twice, and cleared on failure so a retry can actually retry.
 * @type {Promise<void> | null}
 */
let payfastEngine = null;

/**
 * Load Payfast's onsite engine, which is what defines window.payfast_do_onsite_payment.
 *
 * It used to be a <script> tag in app.html, which meant a third-party script on every page for
 * every visitor and a host that could only be changed by hand-editing the built output. Loading it
 * here instead makes config.payfast.engineUrl the switch between the live and sandbox hosts, and
 * keeps Payfast out of the page entirely for anyone who never checks out.
 *
 * @returns {Promise<void>}
 */
function loadPayfastEngine() {
  payfastEngine ??= new Promise((resolve, reject) => {
    const script = document.createElement('script');
    script.src = config.payfast.engineUrl;
    script.async = true;
    script.onload = () => resolve();
    script.onerror = () => {
      payfastEngine = null;
      reject(new Error(`Could not load the Payfast engine from ${config.payfast.engineUrl}`));
    };
    document.head.appendChild(script);
  });
  return payfastEngine;
}

/**
 * Open the PayFast modal
 * @param {string} paymentId - The payment external identifier, provided by the PayFast API
 * @param {number} orderId
 * @returns {Promise<void>}
 */
async function payfastModal(paymentId, orderId) {
  await loadPayfastEngine();
  window.payfast_do_onsite_payment({
    uuid: paymentId,
    return_url: `${window.location.origin}/order-complete/${orderId}`,
    cancel_url: `${window.location.origin}/payment-cancel/${orderId}`
  });
}

/**
 * Initiate payment for an order
 * @param {number} orderId
 * @param {import('$lib/types').PaymentMethod} paymentMethod
 * @returns {Promise<void>}
 */
async function initiatePayment(orderId, paymentMethod) {
  checkoutStore.update((state) => {
    state.isLoading = true;
    return state;
  });
  try {
    const response = await api.post(`/payments`, { orderId, paymentMethod });
    const initiatePaymentResult = await response.json();
    checkoutStore.update((state) => {
      state.initiatePaymentResult = initiatePaymentResult;
      state.error = { isError: false, message: '' };
      return state;
    });
    if (
      initiatePaymentResult.isSuccess &&
      initiatePaymentResult.value &&
      initiatePaymentResult.value.paymentMethod === paymentMethods.payfast
    ) {
      // Awaited, so a failure to load the engine lands in the catch below and surfaces as an error
      // rather than leaving the customer on a spinner with no modal and nothing in the console.
      await payfastModal(initiatePaymentResult.value.externalIdentifier, orderId);
    }
  } catch (e) {
    console.error(e);
    checkoutStore.update((state) => {
      state.initiatePaymentResult = null;
      state.error = { isError: true, message: defaultErrorMessage };
      state.isLoading = false;
      return state;
    });
  }
  if (paymentMethod === paymentMethods.payfast) return;
  checkoutStore.update((state) => {
    state.isLoading = false;
    return state;
  });
}
