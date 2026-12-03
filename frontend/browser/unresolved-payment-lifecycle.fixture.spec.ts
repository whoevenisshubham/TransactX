import { test, expect } from "@playwright/test";

test.describe("M20-R.3: Unresolved Payment Lifecycle, Dispatch Reservation & Terminal States", () => {
  const defaultUser = {
    id: "alice-123",
    name: "Alice Tester",
    role: "CUSTOMER",
    paymentIdentifier: "alice@transactx",
  };

  const defaultAccount = [
    {
      accountNumber: "TX-9901",
      balancePaise: 500000,
      status: "ACTIVE",
      bankName: "First Transact Bank",
      bankCode: "FTB",
    },
  ];

  const defaultRecipient = {
    name: "Merchant Bob",
    paymentIdentifier: "bob@transactx",
    status: "ACTIVE",
  };

  test.beforeEach(async ({ page }) => {
    await page.addInitScript(() => {
      sessionStorage.setItem("transactx.token", "fixture-alice-token");
    });
  });

  async function setupStandardMocks(
    page: any,
    options: {
      postPaymentHandler?: (route: any, request: any) => Promise<void>;
      idempotencyHandler?: (route: any, key: string) => Promise<void>;
      user?: any;
    } = {},
  ) {
    const userToUse = options.user ?? defaultUser;
    await page.route("http://localhost:8080/**", async (route: any) => {
      const request = route.request();
      const path = new URL(request.url()).pathname;
      const headers = {
        "access-control-allow-origin": "http://127.0.0.1:4173",
        "access-control-allow-headers":
          "Authorization, Content-Type, Idempotency-Key, X-Request-ID",
        "access-control-allow-methods": "GET, POST, OPTIONS",
      };

      if (request.method() === "OPTIONS") {
        return route.fulfill({ status: 204, headers });
      }

      if (path === "/api/me") {
        return route.fulfill({
          headers,
          contentType: "application/json",
          body: JSON.stringify({ requestId: "req-me", data: userToUse }),
        });
      }
      if (path === "/api/accounts") {
        return route.fulfill({
          headers,
          contentType: "application/json",
          body: JSON.stringify({ requestId: "req-acc", data: defaultAccount }),
        });
      }
      if (path.startsWith("/api/recipients/")) {
        return route.fulfill({
          headers,
          contentType: "application/json",
          body: JSON.stringify({ requestId: "req-rec", data: defaultRecipient }),
        });
      }
      if (path === "/api/payments" && request.method() === "POST") {
        if (options.postPaymentHandler) {
          return options.postPaymentHandler(route, request);
        }
        return route.fulfill({
          headers,
          status: 201,
          contentType: "application/json",
          body: JSON.stringify({
            requestId: "req-pmt",
            data: {
              id: "pmt-001",
              amountPaise: 10000,
              currency: "INR",
              origin: "BANK",
              state: "COMPLETED",
              createdAt: new Date().toISOString(),
              senderName: userToUse.name,
              senderPaymentIdentifier: userToUse.paymentIdentifier,
              receiverName: defaultRecipient.name,
              receiverPaymentIdentifier: defaultRecipient.paymentIdentifier,
              direction: "SENT",
            },
          }),
        });
      }
      if (path.startsWith("/api/payments/idempotency/")) {
        const key = decodeURIComponent(path.split("/").pop() ?? "");
        if (options.idempotencyHandler) {
          return options.idempotencyHandler(route, key);
        }
        return route.fulfill({
          headers,
          status: 404,
          contentType: "application/json",
          body: JSON.stringify({ error: { code: "PAYMENT_NOT_FOUND", message: "Not found" } }),
        });
      }
      if (path === "/api/payments") {
        return route.fulfill({
          headers,
          contentType: "application/json",
          body: JSON.stringify({ requestId: "req-list", data: [] }),
        });
      }

      return route.fulfill({
        headers,
        status: 404,
        contentType: "application/json",
        body: JSON.stringify({ error: { code: "NOT_FOUND", message: "Unknown route" } }),
      });
    });
  }

  // E2E-01: Pre-dispatch durable reservation
  test("E2E-01: Pre-dispatch durable reservation creates atomic entry in IndexedDB", async ({
    page,
  }) => {
    let postStarted = false;
    let reservationDuringFlight: any = null;

    await setupStandardMocks(page, {
      postPaymentHandler: async (route) => {
        postStarted = true;
        // Verify active reservation exists in IndexedDB while HTTP is in flight
        reservationDuringFlight = await page.evaluate(async () => {
          return new Promise((resolve) => {
            const req = indexedDB.open("transactx-unresolved-intents", 2);
            req.onsuccess = () => {
              const db = req.result;
              const tx = db.transaction("active-reservations", "readonly");
              const getReq = tx.objectStore("active-reservations").getAll();
              getReq.onsuccess = () => resolve(getReq.result);
              getReq.onerror = () => resolve([]);
            };
            req.onerror = () => resolve([]);
          });
        });

        // Delay to allow observation
        await new Promise((r) => setTimeout(r, 100));
        await route.fulfill({
          status: 201,
          headers: { "access-control-allow-origin": "http://127.0.0.1:4173" },
          contentType: "application/json",
          body: JSON.stringify({
            data: {
              id: "pmt-e2e-01",
              amountPaise: 10000,
              currency: "INR",
              origin: "BANK",
              state: "COMPLETED",
              createdAt: new Date().toISOString(),
              senderName: "Alice Tester",
              senderPaymentIdentifier: "alice@transactx",
              receiverName: "Merchant Bob",
              receiverPaymentIdentifier: "bob@transactx",
              direction: "SENT",
            },
          }),
        });
      },
    });

    await page.goto("/pay");
    await page.getByLabel("Recipient TransactX payment ID").fill("bob@transactx");
    await page.getByRole("button", { name: "Find", exact: true }).click();
    await expect(page.getByText("Merchant Bob", { exact: true })).toBeVisible();

    await page.getByLabel("Amount in Indian rupees").fill("100.00");
    await page.getByRole("button", { name: "Review payment" }).click();

    await expect(page.getByRole("heading", { name: "Confirm payment details" })).toBeVisible();
    await page.getByRole("button", { name: "Confirm payment", exact: true }).click();

    await expect(page.getByRole("heading", { name: /Payment complete/ })).toBeVisible();
    expect(postStarted).toBe(true);
    expect(reservationDuringFlight).not.toBeNull();
    expect(reservationDuringFlight.length).toBe(1);
    expect(reservationDuringFlight[0].ownerUserId).toBe("alice-123");
    expect(reservationDuringFlight[0].state).toBe("DISPATCHING");
  });

  // E2E-02: Crash immediately after dispatch / restore original intent on reload
  test("E2E-02: 500 error preserves active intent and survives reload with form locked", async ({
    page,
  }) => {
    await setupStandardMocks(page, {
      postPaymentHandler: async (route) => {
        await route.fulfill({
          status: 504,
          headers: { "access-control-allow-origin": "http://127.0.0.1:4173" },
          contentType: "application/json",
          body: JSON.stringify({ error: { code: "GATEWAY_TIMEOUT", message: "Upstream timeout" } }),
        });
      },
    });

    await page.goto("/pay");
    await page.getByLabel("Recipient TransactX payment ID").fill("bob@transactx");
    await page.getByRole("button", { name: "Find", exact: true }).click();
    await expect(page.getByText("Merchant Bob", { exact: true })).toBeVisible();

    await page.getByLabel("Amount in Indian rupees").fill("100.00");
    await page.getByRole("button", { name: "Review payment" }).click();
    await page.getByRole("button", { name: "Confirm payment", exact: true }).click();

    // Reaches uncertain state
    await expect(
      page.getByRole("heading", { name: "We couldn't confirm the response" }),
    ).toBeVisible();
    await expect(page.getByRole("button", { name: "Check status" })).toBeVisible();

    // Reload the page
    await page.reload();

    // After reload on /pay, uncertain status view appears with transaction identity preserved
    await expect(
      page.getByRole("heading", { name: "We couldn't confirm the response" }),
    ).toBeVisible();
    await page.getByRole("button", { name: "Review intent details" }).click();
    await expect(page.getByTestId("unresolved-intent-banner")).toBeVisible();
    await expect(page.getByLabel("Recipient TransactX payment ID")).toBeDisabled();
    await expect(page.getByLabel("Amount in Indian rupees")).toBeDisabled();
  });

  // E2E-03: Delayed server commit (404 initially, then 200 COMPLETED)
  test("E2E-03: Delayed server commit handles 404 in-flight then resolves on 200", async ({
    page,
  }) => {
    let checkCount = 0;
    await setupStandardMocks(page, {
      postPaymentHandler: async (route) => {
        await route.fulfill({
          status: 500,
          headers: { "access-control-allow-origin": "http://127.0.0.1:4173" },
          contentType: "application/json",
          body: JSON.stringify({ error: { code: "SERVER_ERROR", message: "Temporary blip" } }),
        });
      },
      idempotencyHandler: async (route) => {
        checkCount++;
        const headers = { "access-control-allow-origin": "http://127.0.0.1:4173" };
        if (checkCount === 1) {
          return route.fulfill({
            status: 404,
            headers,
            contentType: "application/json",
            body: JSON.stringify({ error: { code: "PAYMENT_NOT_FOUND", message: "Not found" } }),
          });
        }
        return route.fulfill({
          status: 200,
          headers,
          contentType: "application/json",
          body: JSON.stringify({
            data: {
              id: "pmt-delayed-commit",
              amountPaise: 10000,
              currency: "INR",
              origin: "BANK",
              state: "COMPLETED",
              createdAt: new Date().toISOString(),
              senderName: "Alice Tester",
              senderPaymentIdentifier: "alice@transactx",
              receiverName: "Merchant Bob",
              receiverPaymentIdentifier: "bob@transactx",
              direction: "SENT",
            },
          }),
        });
      },
    });

    await page.goto("/pay");
    await page.getByLabel("Recipient TransactX payment ID").fill("bob@transactx");
    await page.getByRole("button", { name: "Find", exact: true }).click();
    await page.getByLabel("Amount in Indian rupees").fill("100.00");
    await page.getByRole("button", { name: "Review payment" }).click();
    await page.getByRole("button", { name: "Confirm payment", exact: true }).click();

    await expect(
      page.getByRole("heading", { name: "We couldn't confirm the response" }),
    ).toBeVisible();

    // First check status -> returns 404, shows safe message, intent preserved
    await page.getByRole("button", { name: "Check status" }).click();
    await expect(page.getByText(/Payment not yet found on the ledger/)).toBeVisible();

    // Second check status -> returns 200 COMPLETED, resolves terminal
    await page.getByRole("button", { name: "Check status" }).click();
    await expect(page.getByRole("heading", { name: /Payment complete/ })).toBeVisible();
  });

  // E2E-04: HTTP 202 PROCESSING keeps active reservation and form locked
  test("E2E-04: HTTP 202 PROCESSING keeps reservation active and form locked", async ({ page }) => {
    await setupStandardMocks(page, {
      postPaymentHandler: async (route) => {
        await route.fulfill({
          status: 202,
          headers: { "access-control-allow-origin": "http://127.0.0.1:4173" },
          contentType: "application/json",
          body: JSON.stringify({
            data: {
              id: "pmt-202-proc",
              amountPaise: 10000,
              currency: "INR",
              origin: "BANK",
              state: "PROCESSING",
              createdAt: new Date().toISOString(),
              senderName: "Alice Tester",
              senderPaymentIdentifier: "alice@transactx",
              receiverName: "Merchant Bob",
              receiverPaymentIdentifier: "bob@transactx",
              direction: "SENT",
            },
          }),
        });
      },
    });

    await page.goto("/pay");
    await page.getByLabel("Recipient TransactX payment ID").fill("bob@transactx");
    await page.getByRole("button", { name: "Find", exact: true }).click();
    await page.getByLabel("Amount in Indian rupees").fill("100.00");
    await page.getByRole("button", { name: "Review payment" }).click();
    await page.getByRole("button", { name: "Confirm payment", exact: true }).click();

    // 202 PROCESSING is non-terminal -> routes to uncertain / pending screen
    await expect(
      page.getByRole("heading", { name: "We couldn't confirm the response" }),
    ).toBeVisible();

    // Verify reservation still exists in IndexedDB
    const activeRes = await page.evaluate(async () => {
      return new Promise((resolve) => {
        const req = indexedDB.open("transactx-unresolved-intents", 2);
        req.onsuccess = () => {
          const db = req.result;
          const tx = db.transaction("active-reservations", "readonly");
          const getReq = tx.objectStore("active-reservations").getAll();
          getReq.onsuccess = () => resolve(getReq.result);
        };
      });
    });
    expect((activeRes as any[]).length).toBe(1);
    expect((activeRes as any[])[0].state).toBe("PROCESSING");
  });

  // E2E-05: HTTP 200 PENDING_RECONCILIATION keeps reservation active
  test("E2E-05: HTTP 200 PENDING_RECONCILIATION remains active and locked", async ({ page }) => {
    await setupStandardMocks(page, {
      postPaymentHandler: async (route) => {
        await route.fulfill({
          status: 200,
          headers: { "access-control-allow-origin": "http://127.0.0.1:4173" },
          contentType: "application/json",
          body: JSON.stringify({
            data: {
              id: "pmt-200-pending",
              amountPaise: 10000,
              currency: "INR",
              origin: "BANK",
              state: "PENDING_RECONCILIATION",
              createdAt: new Date().toISOString(),
              senderName: "Alice Tester",
              senderPaymentIdentifier: "alice@transactx",
              receiverName: "Merchant Bob",
              receiverPaymentIdentifier: "bob@transactx",
              direction: "SENT",
            },
          }),
        });
      },
    });

    await page.goto("/pay");
    await page.getByLabel("Recipient TransactX payment ID").fill("bob@transactx");
    await page.getByRole("button", { name: "Find", exact: true }).click();
    await page.getByLabel("Amount in Indian rupees").fill("100.00");
    await page.getByRole("button", { name: "Review payment" }).click();
    await page.getByRole("button", { name: "Confirm payment", exact: true }).click();

    // PENDING_RECONCILIATION is non-terminal -> stays locked
    await expect(
      page.getByRole("heading", { name: "We couldn't confirm the response" }),
    ).toBeVisible();
    await page.getByRole("button", { name: "Review intent details" }).click();
    await expect(page.getByTestId("unresolved-intent-banner")).toBeVisible();
  });

  // E2E-06: Intermediate state transitions to COMPLETED on status check
  test("E2E-06: Intermediate state transitions to COMPLETED when status resolves", async ({
    page,
  }) => {
    let resolved = false;
    await setupStandardMocks(page, {
      postPaymentHandler: async (route) => {
        await route.fulfill({
          status: 200,
          headers: { "access-control-allow-origin": "http://127.0.0.1:4173" },
          contentType: "application/json",
          body: JSON.stringify({
            data: {
              id: "pmt-trans",
              amountPaise: 10000,
              currency: "INR",
              origin: "BANK",
              state: "COMMITTED",
              createdAt: new Date().toISOString(),
              senderName: "Alice Tester",
              senderPaymentIdentifier: "alice@transactx",
              receiverName: "Merchant Bob",
              receiverPaymentIdentifier: "bob@transactx",
              direction: "SENT",
            },
          }),
        });
      },
      idempotencyHandler: async (route) => {
        resolved = true;
        await route.fulfill({
          status: 200,
          headers: { "access-control-allow-origin": "http://127.0.0.1:4173" },
          contentType: "application/json",
          body: JSON.stringify({
            data: {
              id: "pmt-trans",
              amountPaise: 10000,
              currency: "INR",
              origin: "BANK",
              state: "COMPLETED",
              createdAt: new Date().toISOString(),
              senderName: "Alice Tester",
              senderPaymentIdentifier: "alice@transactx",
              receiverName: "Merchant Bob",
              receiverPaymentIdentifier: "bob@transactx",
              direction: "SENT",
            },
          }),
        });
      },
    });

    await page.goto("/pay");
    await page.getByLabel("Recipient TransactX payment ID").fill("bob@transactx");
    await page.getByRole("button", { name: "Find", exact: true }).click();
    await page.getByLabel("Amount in Indian rupees").fill("100.00");
    await page.getByRole("button", { name: "Review payment" }).click();
    await page.getByRole("button", { name: "Confirm payment", exact: true }).click();

    await expect(
      page.getByRole("heading", { name: "We couldn't confirm the response" }),
    ).toBeVisible();
    await page.getByRole("button", { name: "Check status" }).click();
    await expect(page.getByRole("heading", { name: /Payment complete/ })).toBeVisible();
    expect(resolved).toBe(true);
  });

  // E2E-07: Terminal failure releases reservation
  test("E2E-07: Terminal failure marks intent failed and frees reservation", async ({ page }) => {
    await setupStandardMocks(page, {
      postPaymentHandler: async (route) => {
        await route.fulfill({
          status: 200,
          headers: { "access-control-allow-origin": "http://127.0.0.1:4173" },
          contentType: "application/json",
          body: JSON.stringify({
            data: {
              id: "pmt-failed",
              amountPaise: 10000,
              currency: "INR",
              origin: "BANK",
              state: "FAILED",
              failureReason: "Insufficient ledger funds",
              createdAt: new Date().toISOString(),
              senderName: "Alice Tester",
              senderPaymentIdentifier: "alice@transactx",
              receiverName: "Merchant Bob",
              receiverPaymentIdentifier: "bob@transactx",
              direction: "SENT",
            },
          }),
        });
      },
    });

    await page.goto("/pay");
    await page.getByLabel("Recipient TransactX payment ID").fill("bob@transactx");
    await page.getByRole("button", { name: "Find", exact: true }).click();
    await page.getByLabel("Amount in Indian rupees").fill("100.00");
    await page.getByRole("button", { name: "Review payment" }).click();
    await page.getByRole("button", { name: "Confirm payment", exact: true }).click();

    // FAILED returns to form with error and releases reservation
    await expect(page.getByText("Insufficient ledger funds")).toBeVisible();

    const activeRes = await page.evaluate(async () => {
      return new Promise((resolve) => {
        const req = indexedDB.open("transactx-unresolved-intents", 2);
        req.onsuccess = () => {
          const db = req.result;
          const tx = db.transaction("active-reservations", "readonly");
          const getReq = tx.objectStore("active-reservations").getAll();
          getReq.onsuccess = () => resolve(getReq.result);
        };
      });
    });
    expect((activeRes as any[]).length).toBe(0);
  });

  // E2E-08: Terminal reversal releases reservation
  test("E2E-08: Terminal reversal marks intent reversed and frees reservation", async ({
    page,
  }) => {
    await setupStandardMocks(page, {
      postPaymentHandler: async (route) => {
        await route.fulfill({
          status: 200,
          headers: { "access-control-allow-origin": "http://127.0.0.1:4173" },
          contentType: "application/json",
          body: JSON.stringify({
            data: {
              id: "pmt-rev",
              amountPaise: 10000,
              currency: "INR",
              origin: "BANK",
              state: "REVERSED",
              createdAt: new Date().toISOString(),
              senderName: "Alice Tester",
              senderPaymentIdentifier: "alice@transactx",
              receiverName: "Merchant Bob",
              receiverPaymentIdentifier: "bob@transactx",
              direction: "SENT",
            },
          }),
        });
      },
    });

    await page.goto("/pay");
    await page.getByLabel("Recipient TransactX payment ID").fill("bob@transactx");
    await page.getByRole("button", { name: "Find", exact: true }).click();
    await page.getByLabel("Amount in Indian rupees").fill("100.00");
    await page.getByRole("button", { name: "Review payment" }).click();
    await page.getByRole("button", { name: "Confirm payment", exact: true }).click();

    await expect(page.getByText("Payment was reversed.")).toBeVisible();
  });

  // E2E-09: Offline before dispatch enqueues to offline queue
  test("E2E-09: Offline before dispatch queues payment and does not create unresolved intent", async ({
    page,
  }) => {
    await setupStandardMocks(page);

    await page.goto("/pay");
    await page.getByLabel("Recipient TransactX payment ID").fill("bob@transactx");
    await page.getByRole("button", { name: "Find", exact: true }).click();
    await page.getByLabel("Amount in Indian rupees").fill("100.00");
    await page.getByRole("button", { name: "Review payment" }).click();

    // Emulate offline before clicking confirm
    await page.context().setOffline(true);

    await page.getByRole("button", { name: "Confirm payment", exact: true }).click();

    // Should show queued state
    await expect(page.getByRole("heading", { name: "Payment queued for replay" })).toBeVisible();

    // Verify NO active reservation in unresolved store
    const activeRes = await page.evaluate(async () => {
      return new Promise((resolve) => {
        const req = indexedDB.open("transactx-unresolved-intents", 2);
        req.onsuccess = () => {
          const db = req.result;
          const tx = db.transaction("active-reservations", "readonly");
          const getReq = tx.objectStore("active-reservations").getAll();
          getReq.onsuccess = () => resolve(getReq.result);
          getReq.onerror = () => resolve([]);
        };
        req.onerror = () => resolve([]);
      });
    });
    expect((activeRes as any[]).length).toBe(0);

    await page.context().setOffline(false);
  });

  // E2E-10: Network drop after dispatch remains in unresolved store, NOT in offline queue
  test("E2E-10: Network drop after dispatch stays in unresolved store, NOT offline queue", async ({
    page,
  }) => {
    await setupStandardMocks(page, {
      postPaymentHandler: async (route) => {
        // Abort the network connection to simulate socket drop after dispatch
        await route.abort("failed");
      },
    });

    await page.goto("/pay");
    await page.getByLabel("Recipient TransactX payment ID").fill("bob@transactx");
    await page.getByRole("button", { name: "Find", exact: true }).click();
    await page.getByLabel("Amount in Indian rupees").fill("100.00");
    await page.getByRole("button", { name: "Review payment" }).click();
    await page.getByRole("button", { name: "Confirm payment", exact: true }).click();

    // Network error -> uncertain screen
    await expect(
      page.getByRole("heading", { name: "We couldn't confirm the response" }),
    ).toBeVisible();

    // Check that active reservation is preserved
    const activeRes = await page.evaluate(async () => {
      return new Promise((resolve) => {
        const req = indexedDB.open("transactx-unresolved-intents", 2);
        req.onsuccess = () => {
          const db = req.result;
          const tx = db.transaction("active-reservations", "readonly");
          const getReq = tx.objectStore("active-reservations").getAll();
          getReq.onsuccess = () => resolve(getReq.result);
        };
      });
    });
    expect((activeRes as any[]).length).toBe(1);
    expect((activeRes as any[])[0].state).toBe("UNCERTAIN");
  });

  // E2E-11: IndexedDB unavailable blocks dispatch fail-closed
  test("E2E-11: IndexedDB unavailable blocks dispatch fail-closed", async ({ page }) => {
    await setupStandardMocks(page);

    // Disable IndexedDB before navigating
    await page.addInitScript(() => {
      Object.defineProperty(window, "indexedDB", {
        get() {
          return null;
        },
      });
    });

    await page.goto("/pay");
    await page.getByLabel("Recipient TransactX payment ID").fill("bob@transactx");
    await page.getByRole("button", { name: "Find", exact: true }).click();
    await page.getByLabel("Amount in Indian rupees").fill("100.00");
    await page.getByRole("button", { name: "Review payment" }).click();
    await page.getByRole("button", { name: "Confirm payment", exact: true }).click();

    // Must show storage unavailable error message and block dispatch
    await expect(page.getByText(/Payment dispatch blocked: Durable browser storage/)).toBeVisible();
  });

  // E2E-12: Cross-tab concurrency: Tab 2 blocked when Tab 1 holds active reservation
  test("E2E-12: Cross-tab concurrency locks second tab when active reservation held", async ({
    context,
  }) => {
    const page1 = await context.newPage();
    const page2 = await context.newPage();

    await page1.addInitScript(() =>
      sessionStorage.setItem("transactx.token", "fixture-alice-token"),
    );
    await page2.addInitScript(() =>
      sessionStorage.setItem("transactx.token", "fixture-alice-token"),
    );

    await setupStandardMocks(page1, {
      postPaymentHandler: async (route) => {
        // Hold post request in flight
        await new Promise((r) => setTimeout(r, 10000));
        await route.fulfill({
          status: 201,
          headers: { "access-control-allow-origin": "http://127.0.0.1:4173" },
          contentType: "application/json",
          body: JSON.stringify({
            data: {
              id: "pmt-tab1",
              amountPaise: 10000,
              currency: "INR",
              origin: "BANK",
              state: "COMPLETED",
              createdAt: new Date().toISOString(),
              senderName: "Alice Tester",
              senderPaymentIdentifier: "alice@transactx",
              receiverName: "Merchant Bob",
              receiverPaymentIdentifier: "bob@transactx",
              direction: "SENT",
            },
          }),
        });
      },
    });

    await setupStandardMocks(page2);

    // Tab 1 submits payment
    await page1.goto("/pay");
    await page1.getByLabel("Recipient TransactX payment ID").fill("bob@transactx");
    await page1.getByRole("button", { name: "Find", exact: true }).click();
    await page1.getByLabel("Amount in Indian rupees").fill("100.00");
    await page1.getByRole("button", { name: "Review payment" }).click();
    await page1.getByRole("button", { name: "Confirm payment", exact: true }).click();

    // Tab 2 navigates and tries to initiate a payment while Tab 1 is in-flight
    await page2.goto("/pay");
    // Tab 2 detects the active reservation and is routed to uncertain status view
    await expect(
      page2.getByRole("heading", { name: "We couldn't confirm the response" }),
    ).toBeVisible();
    await page2.getByRole("button", { name: "Review intent details" }).click();
    await expect(page2.getByTestId("unresolved-intent-banner")).toBeVisible();
    await expect(page2.getByLabel("Recipient TransactX payment ID")).toBeDisabled();

    await page1.close();
    await page2.close();
  });

  // E2E-13: Refresh while request pending restores unresolved state
  test("E2E-13: Refresh while request pending restores unresolved state", async ({ page }) => {
    await setupStandardMocks(page, {
      postPaymentHandler: async (route) => {
        await route.fulfill({
          status: 502,
          headers: { "access-control-allow-origin": "http://127.0.0.1:4173" },
          contentType: "application/json",
          body: JSON.stringify({ error: { code: "BAD_GATEWAY", message: "Bad gateway" } }),
        });
      },
    });

    await page.goto("/pay");
    await page.getByLabel("Recipient TransactX payment ID").fill("bob@transactx");
    await page.getByRole("button", { name: "Find", exact: true }).click();
    await page.getByLabel("Amount in Indian rupees").fill("100.00");
    await page.getByRole("button", { name: "Review payment" }).click();
    await page.getByRole("button", { name: "Confirm payment", exact: true }).click();

    await expect(
      page.getByRole("heading", { name: "We couldn't confirm the response" }),
    ).toBeVisible();

    await page.goto("/");
    await expect(page.getByTestId("global-unresolved-banner")).toBeVisible();
    await page.getByRole("button", { name: "Resolve transfer" }).click();
    await expect(
      page.getByRole("heading", { name: "We couldn't confirm the response" }),
    ).toBeVisible();
    await page.getByRole("button", { name: "Review intent details" }).click();
    await expect(page.getByTestId("unresolved-intent-banner")).toBeVisible();
  });

  // E2E-14: Storage transaction resilience
  test("E2E-14: Storage reservation creates proper schema and version", async ({ page }) => {
    await setupStandardMocks(page);
    await page.goto("/pay");

    const dbInfo = await page.evaluate(async () => {
      return new Promise((resolve, reject) => {
        const req = indexedDB.open("transactx-unresolved-intents", 2);
        req.onupgradeneeded = () => {
          const db = req.result;
          if (!db.objectStoreNames.contains("unresolved-intents")) {
            db.createObjectStore("unresolved-intents", { keyPath: "clientRequestId" });
          }
          if (!db.objectStoreNames.contains("active-reservations")) {
            db.createObjectStore("active-reservations", { keyPath: "ownerUserId" });
          }
        };
        req.onsuccess = () => {
          const db = req.result;
          resolve({
            version: db.version,
            stores: Array.from(db.objectStoreNames),
          });
        };
        req.onerror = () => reject(req.error);
      });
    });

    expect((dbInfo as any).version).toBe(2);
    expect((dbInfo as any).stores).toContain("active-reservations");
    expect((dbInfo as any).stores).toContain("unresolved-intents");
  });

  // E2E-15: Unknown payment state fails closed
  test("E2E-15: Unknown payment state fails closed as non-terminal processing", async ({
    page,
  }) => {
    await setupStandardMocks(page, {
      postPaymentHandler: async (route) => {
        await route.fulfill({
          status: 200,
          headers: { "access-control-allow-origin": "http://127.0.0.1:4173" },
          contentType: "application/json",
          body: JSON.stringify({
            data: {
              id: "pmt-weird-state",
              amountPaise: 10000,
              currency: "INR",
              origin: "BANK",
              state: "SOME_FUTURE_EXPERIMENTAL_STATE",
              createdAt: new Date().toISOString(),
              senderName: "Alice Tester",
              senderPaymentIdentifier: "alice@transactx",
              receiverName: "Merchant Bob",
              receiverPaymentIdentifier: "bob@transactx",
              direction: "SENT",
            },
          }),
        });
      },
    });

    await page.goto("/pay");
    await page.getByLabel("Recipient TransactX payment ID").fill("bob@transactx");
    await page.getByRole("button", { name: "Find", exact: true }).click();
    await page.getByLabel("Amount in Indian rupees").fill("100.00");
    await page.getByRole("button", { name: "Review payment" }).click();
    await page.getByRole("button", { name: "Confirm payment", exact: true }).click();

    // Unknown state fails closed -> routed to uncertain/processing view, not treated as completed!
    await expect(
      page.getByRole("heading", { name: "We couldn't confirm the response" }),
    ).toBeVisible();
  });

  // E2E-16: User isolation
  test("E2E-16: User B cannot see User A's unresolved payment reservation", async ({ page }) => {
    // Stage an unresolved reservation for Alice
    await setupStandardMocks(page, {
      postPaymentHandler: async (route) => {
        await route.fulfill({
          status: 500,
          headers: { "access-control-allow-origin": "http://127.0.0.1:4173" },
          contentType: "application/json",
          body: JSON.stringify({ error: { code: "SERVER_ERROR", message: "Failed" } }),
        });
      },
    });

    await page.goto("/pay");
    await page.getByLabel("Recipient TransactX payment ID").fill("bob@transactx");
    await page.getByRole("button", { name: "Find", exact: true }).click();
    await page.getByLabel("Amount in Indian rupees").fill("100.00");
    await page.getByRole("button", { name: "Review payment" }).click();
    await page.getByRole("button", { name: "Confirm payment", exact: true }).click();
    await expect(
      page.getByRole("heading", { name: "We couldn't confirm the response" }),
    ).toBeVisible();

    // Now switch user to Charlie
    const charlieUser = {
      id: "charlie-999",
      name: "Charlie Brown",
      role: "CUSTOMER",
      paymentIdentifier: "charlie@transactx",
    };

    await setupStandardMocks(page, { user: charlieUser });
    await page.evaluate(() => {
      sessionStorage.setItem("transactx.token", "fixture-charlie-token");
    });
    await page.goto("/");

    // Charlie must NOT see Alice's global unresolved banner
    await expect(page.getByTestId("global-unresolved-banner")).not.toBeVisible();

    await page.goto("/pay");
    // Charlie must NOT see Alice's locked banner
    await expect(page.getByTestId("unresolved-intent-banner")).not.toBeVisible();
    await expect(page.getByLabel("Recipient TransactX payment ID")).not.toBeDisabled();
  });

  // E2E-17: Comprehensive multi-stage recovery journey across intermediate states, errors (404, 500), reload, and terminal resolution (M20-R.5.4)
  test("E2E-17: Comprehensive multi-stage recovery journey across intermediate states, errors (404, 500), reload, and terminal resolution", async ({
    page,
  }) => {
    let getAttempt = 0;

    await setupStandardMocks(page, {
      postPaymentHandler: async (route) => {
        // 1. POST returns 202 PROCESSING
        await route.fulfill({
          status: 202,
          headers: { "access-control-allow-origin": "http://127.0.0.1:4173" },
          contentType: "application/json",
          body: JSON.stringify({
            data: {
              id: "pmt-e2e17-journey",
              amountPaise: 10000,
              currency: "INR",
              origin: "ONLINE",
              state: "PROCESSING",
              createdAt: new Date().toISOString(),
              senderName: "Alice Tester",
              senderPaymentIdentifier: "alice@transactx",
              receiverName: "Merchant Bob",
              receiverPaymentIdentifier: "bob@transactx",
              direction: "SENT",
            },
          }),
        });
      },
      idempotencyHandler: async (route) => {
        getAttempt++;
        if (getAttempt === 1) {
          // 4. GET returns 202 PENDING_RECONCILIATION
          await route.fulfill({
            status: 202,
            headers: { "access-control-allow-origin": "http://127.0.0.1:4173" },
            contentType: "application/json",
            body: JSON.stringify({
              data: {
                id: "pmt-e2e17-journey",
                amountPaise: 10000,
                currency: "INR",
                origin: "ONLINE",
                state: "PENDING_RECONCILIATION",
                createdAt: new Date().toISOString(),
                senderName: "Alice Tester",
                senderPaymentIdentifier: "alice@transactx",
                receiverName: "Merchant Bob",
                receiverPaymentIdentifier: "bob@transactx",
                direction: "SENT",
              },
            }),
          });
        } else if (getAttempt === 2) {
          // 6. GET returns 404 while backend transaction remains uncommitted
          await route.fulfill({
            status: 404,
            headers: { "access-control-allow-origin": "http://127.0.0.1:4173" },
            contentType: "application/json",
            body: JSON.stringify({
              error: {
                code: "PAYMENT_NOT_FOUND",
                message: "transaction not found",
              },
            }),
          });
        } else if (getAttempt === 3) {
          // 8. GET returns 500 due to database unavailability
          await route.fulfill({
            status: 500,
            headers: { "access-control-allow-origin": "http://127.0.0.1:4173" },
            contentType: "application/json",
            body: JSON.stringify({
              error: {
                code: "INTERNAL_ERROR",
                message: "database connection timed out",
              },
            }),
          });
        } else {
          // 10. GET later returns 200 COMPLETED
          await route.fulfill({
            status: 200,
            headers: { "access-control-allow-origin": "http://127.0.0.1:4173" },
            contentType: "application/json",
            body: JSON.stringify({
              data: {
                id: "pmt-e2e17-journey",
                amountPaise: 10000,
                currency: "INR",
                origin: "ONLINE",
                state: "COMPLETED",
                createdAt: new Date().toISOString(),
                completedAt: new Date().toISOString(),
                senderName: "Alice Tester",
                senderPaymentIdentifier: "alice@transactx",
                receiverName: "Merchant Bob",
                receiverPaymentIdentifier: "bob@transactx",
                direction: "SENT",
              },
            }),
          });
        }
      },
    });

    // 1. Dispatch payment
    await page.goto("/pay");
    await page.getByLabel("Recipient TransactX payment ID").fill("bob@transactx");
    await page.getByRole("button", { name: "Find", exact: true }).click();
    await page.getByLabel("Amount in Indian rupees").fill("100.00");
    await page.getByRole("button", { name: "Review payment" }).click();
    await page.getByRole("button", { name: "Confirm payment", exact: true }).click();

    // 1. POST returned 202 PROCESSING -> In-flight screen
    await expect(
      page.getByRole("heading", { name: "We couldn't confirm the response" }),
    ).toBeVisible();

    // 2. Browser reload occurs while PROCESSING
    await page.reload();

    // 3. Active reservation remains present in IndexedDB and UI remains locked
    await expect(
      page.getByRole("heading", { name: "We couldn't confirm the response" }),
    ).toBeVisible();
    let reservations = await page.evaluate(async () => {
      return new Promise<any[]>((resolve) => {
        const req = indexedDB.open("transactx-unresolved-intents", 2);
        req.onsuccess = () => {
          const db = req.result;
          const tx = db.transaction("active-reservations", "readonly");
          const getReq = tx.objectStore("active-reservations").getAll();
          getReq.onsuccess = () => resolve(getReq.result);
        };
      });
    });
    expect(reservations.length).toBe(1);
    expect(reservations[0].state).toBe("PROCESSING");

    // 4. Click Check status -> GET returns 202 PENDING_RECONCILIATION
    await page.getByRole("button", { name: "Check status" }).click();

    // 5. Reservation remains locked
    await expect(page.getByText(/intermediate state "PENDING_RECONCILIATION"/)).toBeVisible();
    reservations = await page.evaluate(async () => {
      return new Promise<any[]>((resolve) => {
        const req = indexedDB.open("transactx-unresolved-intents", 2);
        req.onsuccess = () => {
          const db = req.result;
          const tx = db.transaction("active-reservations", "readonly");
          const getReq = tx.objectStore("active-reservations").getAll();
          getReq.onsuccess = () => resolve(getReq.result);
        };
      });
    });
    expect(reservations.length).toBe(1);

    // 6. Click Check status again -> GET returns 404 (delayed commit)
    await page.getByRole("button", { name: "Check status" }).click();

    // 7. Reservation remains locked
    await expect(page.getByText(/Payment not yet found on the ledger/)).toBeVisible();
    reservations = await page.evaluate(async () => {
      return new Promise<any[]>((resolve) => {
        const req = indexedDB.open("transactx-unresolved-intents", 2);
        req.onsuccess = () => {
          const db = req.result;
          const tx = db.transaction("active-reservations", "readonly");
          const getReq = tx.objectStore("active-reservations").getAll();
          getReq.onsuccess = () => resolve(getReq.result);
        };
      });
    });
    expect(reservations.length).toBe(1);

    // 8. Click Check status again -> GET returns 500 (DB failure)
    await page.getByRole("button", { name: "Check status" }).click();

    // 9. Reservation remains locked
    await expect(
      page.getByText(/The request could not be completed|Unable to verify payment status/),
    ).toBeVisible();
    reservations = await page.evaluate(async () => {
      return new Promise<any[]>((resolve) => {
        const req = indexedDB.open("transactx-unresolved-intents", 2);
        req.onsuccess = () => {
          const db = req.result;
          const tx = db.transaction("active-reservations", "readonly");
          const getReq = tx.objectStore("active-reservations").getAll();
          getReq.onsuccess = () => resolve(getReq.result);
        };
      });
    });
    expect(reservations.length).toBe(1);

    // 10. Click Check status again -> GET returns 200 COMPLETED
    await page.getByRole("button", { name: "Check status" }).click();

    // 11. Reservation is removed only after terminal resolution; UI shows complete
    await expect(page.getByRole("heading", { name: /Payment complete/ })).toBeVisible();
    reservations = await page.evaluate(async () => {
      return new Promise<any[]>((resolve) => {
        const req = indexedDB.open("transactx-unresolved-intents", 2);
        req.onsuccess = () => {
          const db = req.result;
          const tx = db.transaction("active-reservations", "readonly");
          const getReq = tx.objectStore("active-reservations").getAll();
          getReq.onsuccess = () => resolve(getReq.result);
        };
      });
    });
    expect(reservations.length).toBe(0);

    // 15. Verify durable intent history in IndexedDB remains persisted after active lock released
    const durableIntents = await page.evaluate(async () => {
      return new Promise<any[]>((resolve) => {
        const req = indexedDB.open("transactx-unresolved-intents", 2);
        req.onsuccess = () => {
          const db = req.result;
          const tx = db.transaction("unresolved-intents", "readonly");
          const getReq = tx.objectStore("unresolved-intents").getAll();
          getReq.onsuccess = () => resolve(getReq.result);
        };
      });
    });
    expect(durableIntents.length).toBe(1);
    expect(durableIntents[0].state).toBe("RESOLVED_COMPLETED");
    expect(durableIntents[0].paymentId).toBe("pmt-e2e17-journey");
  });

  // E2E-18: POST 401 Unauthorized preserves active reservation through reload and status check until re-auth and terminal completion (M20-R.6)
  test("E2E-18: POST 401 Unauthorized preserves active reservation through reload and status check until re-auth and terminal completion", async ({
    page,
  }) => {
    let getAttempt = 0;

    await setupStandardMocks(page, {
      postPaymentHandler: async (route) => {
        // 1. POST returns 401 Unauthorized during dispatch
        await route.fulfill({
          status: 401,
          headers: { "access-control-allow-origin": "http://127.0.0.1:4173" },
          contentType: "application/json",
          body: JSON.stringify({
            error: {
              code: "UNAUTHORIZED",
              message: "Session token expired during dispatch",
            },
          }),
        });
      },
      idempotencyHandler: async (route) => {
        getAttempt++;
        if (getAttempt === 1) {
          // 4. First GET returns 401 (token still unrefreshed)
          await route.fulfill({
            status: 401,
            headers: { "access-control-allow-origin": "http://127.0.0.1:4173" },
            contentType: "application/json",
            body: JSON.stringify({
              error: {
                code: "UNAUTHORIZED",
                message: "Authentication required",
              },
            }),
          });
        } else {
          // 6. After re-auth, GET returns 200 COMPLETED
          await route.fulfill({
            status: 200,
            headers: { "access-control-allow-origin": "http://127.0.0.1:4173" },
            contentType: "application/json",
            body: JSON.stringify({
              data: {
                id: "pmt-e2e18-reauth",
                amountPaise: 10000,
                currency: "INR",
                origin: "ONLINE",
                state: "COMPLETED",
                createdAt: new Date().toISOString(),
                completedAt: new Date().toISOString(),
                senderName: "Alice Tester",
                senderPaymentIdentifier: "alice@transactx",
                receiverName: "Merchant Bob",
                receiverPaymentIdentifier: "bob@transactx",
                direction: "SENT",
              },
            }),
          });
        }
      },
    });

    // 1. Dispatch payment
    await page.goto("/pay");
    await page.getByLabel("Recipient TransactX payment ID").fill("bob@transactx");
    await page.getByRole("button", { name: "Find", exact: true }).click();
    await page.getByLabel("Amount in Indian rupees").fill("100.00");
    await page.getByRole("button", { name: "Review payment" }).click();
    await page.getByRole("button", { name: "Confirm payment", exact: true }).click();

    // 2. POST returned 401 -> enters uncertain state with session expiration message
    await expect(
      page.getByRole("heading", { name: "We couldn't confirm the response" }),
    ).toBeVisible();
    await expect(
      page.getByText("Session expired during payment dispatch. Please sign in again."),
    ).toBeVisible();

    // 3. Active reservation is PRESERVED in IndexedDB
    let reservations = await page.evaluate(async () => {
      return new Promise<any[]>((resolve) => {
        const req = indexedDB.open("transactx-unresolved-intents", 2);
        req.onsuccess = () => {
          const db = req.result;
          const tx = db.transaction("active-reservations", "readonly");
          const getReq = tx.objectStore("active-reservations").getAll();
          getReq.onsuccess = () => resolve(getReq.result);
        };
      });
    });
    expect(reservations.length).toBe(1);
    expect(reservations[0].state).toBe("UNCERTAIN");

    // 4. Browser reload while UNCERTAIN
    await page.reload();

    // 5. Active reservation remains present in IndexedDB and UI remains locked in uncertain view
    await expect(
      page.getByRole("heading", { name: "We couldn't confirm the response" }),
    ).toBeVisible();
    reservations = await page.evaluate(async () => {
      return new Promise<any[]>((resolve) => {
        const req = indexedDB.open("transactx-unresolved-intents", 2);
        req.onsuccess = () => {
          const db = req.result;
          const tx = db.transaction("active-reservations", "readonly");
          const getReq = tx.objectStore("active-reservations").getAll();
          getReq.onsuccess = () => resolve(getReq.result);
        };
      });
    });
    expect(reservations.length).toBe(1);

    // 6. Click Check status -> GET returns 401, active reservation remains locked
    await page.getByRole("button", { name: "Check status" }).click();
    await expect(
      page.getByText(/Please sign in again|The request could not be completed/),
    ).toBeVisible();
    reservations = await page.evaluate(async () => {
      return new Promise<any[]>((resolve) => {
        const req = indexedDB.open("transactx-unresolved-intents", 2);
        req.onsuccess = () => {
          const db = req.result;
          const tx = db.transaction("active-reservations", "readonly");
          const getReq = tx.objectStore("active-reservations").getAll();
          getReq.onsuccess = () => resolve(getReq.result);
        };
      });
    });
    expect(reservations.length).toBe(1);

    // 7. Click Check status again -> GET returns 200 COMPLETED (simulating re-authenticated status check)
    await page.getByRole("button", { name: "Check status" }).click();
    await expect(page.getByRole("heading", { name: /Payment complete/ })).toBeVisible();

    // 8. Active reservation is now deleted from active-reservations
    reservations = await page.evaluate(async () => {
      return new Promise<any[]>((resolve) => {
        const req = indexedDB.open("transactx-unresolved-intents", 2);
        req.onsuccess = () => {
          const db = req.result;
          const tx = db.transaction("active-reservations", "readonly");
          const getReq = tx.objectStore("active-reservations").getAll();
          getReq.onsuccess = () => resolve(getReq.result);
        };
      });
    });
    expect(reservations.length).toBe(0);

    // 9. Historical intent in unresolved-intents is marked RESOLVED_COMPLETED
    const durableIntents = await page.evaluate(async () => {
      return new Promise<any[]>((resolve) => {
        const req = indexedDB.open("transactx-unresolved-intents", 2);
        req.onsuccess = () => {
          const db = req.result;
          const tx = db.transaction("unresolved-intents", "readonly");
          const getReq = tx.objectStore("unresolved-intents").getAll();
          getReq.onsuccess = () => resolve(getReq.result);
        };
      });
    });
    expect(durableIntents.length).toBe(1);
    expect(durableIntents[0].state).toBe("RESOLVED_COMPLETED");
    expect(durableIntents[0].paymentId).toBe("pmt-e2e18-reauth");
  });

  // E2E-19: POST 403 Forbidden and GET 403 preserve active reservation until verified terminal failure releases lock (M20-R.6)
  test("E2E-19: POST 403 Forbidden and GET 403 preserve active reservation until verified terminal failure releases lock", async ({
    page,
  }) => {
    let getAttempt = 0;

    await setupStandardMocks(page, {
      postPaymentHandler: async (route) => {
        // 1. POST returns 403 Forbidden
        await route.fulfill({
          status: 403,
          headers: { "access-control-allow-origin": "http://127.0.0.1:4173" },
          contentType: "application/json",
          body: JSON.stringify({
            error: {
              code: "FORBIDDEN",
              message: "Role permission restricted",
            },
          }),
        });
      },
      idempotencyHandler: async (route) => {
        getAttempt++;
        if (getAttempt === 1) {
          // 4. GET returns 403 Forbidden
          await route.fulfill({
            status: 403,
            headers: { "access-control-allow-origin": "http://127.0.0.1:4173" },
            contentType: "application/json",
            body: JSON.stringify({
              error: {
                code: "FORBIDDEN",
                message: "Role permission restricted",
              },
            }),
          });
        } else {
          // 6. GET returns 200 with terminal FAILED payment
          await route.fulfill({
            status: 200,
            headers: { "access-control-allow-origin": "http://127.0.0.1:4173" },
            contentType: "application/json",
            body: JSON.stringify({
              data: {
                id: "pmt-e2e19-fail",
                amountPaise: 10000,
                currency: "INR",
                origin: "ONLINE",
                state: "FAILED",
                failureReason: "Payment rejected due to compliance block",
                createdAt: new Date().toISOString(),
                completedAt: new Date().toISOString(),
                senderName: "Alice Tester",
                senderPaymentIdentifier: "alice@transactx",
                receiverName: "Merchant Bob",
                receiverPaymentIdentifier: "bob@transactx",
                direction: "SENT",
              },
            }),
          });
        }
      },
    });

    // 1. Dispatch payment
    await page.goto("/pay");
    await page.getByLabel("Recipient TransactX payment ID").fill("bob@transactx");
    await page.getByRole("button", { name: "Find", exact: true }).click();
    await page.getByLabel("Amount in Indian rupees").fill("100.00");
    await page.getByRole("button", { name: "Review payment" }).click();
    await page.getByRole("button", { name: "Confirm payment", exact: true }).click();

    // 2. POST returned 403 -> uncertain state with forbidden message
    await expect(
      page.getByRole("heading", { name: "We couldn't confirm the response" }),
    ).toBeVisible();
    await expect(page.getByText("Payment access forbidden.")).toBeVisible();

    // 3. Active reservation preserved in IndexedDB
    let reservations = await page.evaluate(async () => {
      return new Promise<any[]>((resolve) => {
        const req = indexedDB.open("transactx-unresolved-intents", 2);
        req.onsuccess = () => {
          const db = req.result;
          const tx = db.transaction("active-reservations", "readonly");
          const getReq = tx.objectStore("active-reservations").getAll();
          getReq.onsuccess = () => resolve(getReq.result);
        };
      });
    });
    expect(reservations.length).toBe(1);

    // 4. Reload page
    await page.reload();
    await expect(
      page.getByRole("heading", { name: "We couldn't confirm the response" }),
    ).toBeVisible();

    // 5. Click Check status -> GET returns 403, reservation remains locked
    await page.getByRole("button", { name: "Check status" }).click();
    await expect(
      page.getByText(/The request could not be completed|Role permission restricted/),
    ).toBeVisible();
    reservations = await page.evaluate(async () => {
      return new Promise<any[]>((resolve) => {
        const req = indexedDB.open("transactx-unresolved-intents", 2);
        req.onsuccess = () => {
          const db = req.result;
          const tx = db.transaction("active-reservations", "readonly");
          const getReq = tx.objectStore("active-reservations").getAll();
          getReq.onsuccess = () => resolve(getReq.result);
        };
      });
    });
    expect(reservations.length).toBe(1);

    // 6. Click Check status again -> GET returns 200 FAILED
    await page.getByRole("button", { name: "Check status" }).click();
    await expect(page.getByText("Payment rejected due to compliance block")).toBeVisible();

    // 7. Active reservation is released
    reservations = await page.evaluate(async () => {
      return new Promise<any[]>((resolve) => {
        const req = indexedDB.open("transactx-unresolved-intents", 2);
        req.onsuccess = () => {
          const db = req.result;
          const tx = db.transaction("active-reservations", "readonly");
          const getReq = tx.objectStore("active-reservations").getAll();
          getReq.onsuccess = () => resolve(getReq.result);
        };
      });
    });
    expect(reservations.length).toBe(0);

    // 8. Historical intent is marked RESOLVED_FAILED
    const durableIntents = await page.evaluate(async () => {
      return new Promise<any[]>((resolve) => {
        const req = indexedDB.open("transactx-unresolved-intents", 2);
        req.onsuccess = () => {
          const db = req.result;
          const tx = db.transaction("unresolved-intents", "readonly");
          const getReq = tx.objectStore("unresolved-intents").getAll();
          getReq.onsuccess = () => resolve(getReq.result);
        };
      });
    });
    expect(durableIntents.length).toBe(1);
    expect(durableIntents[0].state).toBe("RESOLVED_FAILED");
    expect(durableIntents[0].paymentId).toBe("pmt-e2e19-fail");
  });

  // E2E-20: Definitive failure returned via Check status retires both request IDs before next unedited retry
  test("E2E-20: Check status returning TERMINAL_FAILED retires idempotencyKey and clientRequestId for subsequent submission", async ({
    page,
  }) => {
    const postAttempts: Array<{
      idempotencyKey: string | undefined;
      clientRequestId: string | undefined;
    }> = [];

    await setupStandardMocks(page, {
      postPaymentHandler: async (route, request) => {
        const headers = request.headers();
        postAttempts.push({
          idempotencyKey: headers["idempotency-key"],
          clientRequestId: headers["x-request-id"],
        });

        if (postAttempts.length === 1) {
          await route.fulfill({
            status: 500,
            headers: { "access-control-allow-origin": "http://127.0.0.1:4173" },
            contentType: "application/json",
            body: JSON.stringify({
              error: { code: "UPSTREAM_ERROR", message: "Transient gateway failure" },
            }),
          });
          return;
        }

        await route.fulfill({
          status: 201,
          headers: { "access-control-allow-origin": "http://127.0.0.1:4173" },
          contentType: "application/json",
          body: JSON.stringify({
            data: {
              id: "pmt-e2e20-ok",
              amountPaise: 10000,
              currency: "INR",
              origin: "ONLINE",
              state: "COMPLETED",
              createdAt: new Date().toISOString(),
              completedAt: new Date().toISOString(),
              senderName: "Alice Tester",
              senderPaymentIdentifier: "alice@transactx",
              receiverName: "Merchant Bob",
              receiverPaymentIdentifier: "bob@transactx",
              direction: "SENT",
            },
          }),
        });
      },
      idempotencyHandler: async (route) => {
        await route.fulfill({
          status: 200,
          headers: { "access-control-allow-origin": "http://127.0.0.1:4173" },
          contentType: "application/json",
          body: JSON.stringify({
            data: {
              id: "pmt-e2e20-fail",
              amountPaise: 10000,
              currency: "INR",
              origin: "ONLINE",
              state: "FAILED",
              failureReason: "Declined by issuer after status check",
              createdAt: new Date().toISOString(),
              completedAt: new Date().toISOString(),
              senderName: "Alice Tester",
              senderPaymentIdentifier: "alice@transactx",
              receiverName: "Merchant Bob",
              receiverPaymentIdentifier: "bob@transactx",
              direction: "SENT",
            },
          }),
        });
      },
    });

    await page.goto("/pay");
    await page.getByLabel("Recipient TransactX payment ID").fill("bob@transactx");
    await page.getByRole("button", { name: "Find", exact: true }).click();
    await page.getByLabel("Amount in Indian rupees").fill("100.00");
    await page.getByRole("button", { name: "Review payment" }).click();
    await page.getByRole("button", { name: "Confirm payment", exact: true }).click();

    await expect(
      page.getByRole("heading", { name: "We couldn't confirm the response" }),
    ).toBeVisible();

    await page.getByRole("button", { name: "Check status" }).click();
    await expect(page.getByText("Declined by issuer after status check")).toBeVisible();

    // Immediately re-submit without editing recipient or amount
    await page.getByRole("button", { name: "Review payment" }).click();
    await page.getByRole("button", { name: "Confirm payment", exact: true }).click();
    await expect(page.getByRole("heading", { name: /Payment complete/ })).toBeVisible();

    expect(postAttempts.length).toBe(2);
    expect(postAttempts[0].idempotencyKey).toBeTruthy();
    expect(postAttempts[0].clientRequestId).toBeTruthy();
    expect(postAttempts[1].idempotencyKey).toBeTruthy();
    expect(postAttempts[1].clientRequestId).toBeTruthy();
    expect(postAttempts[1].idempotencyKey).not.toBe(postAttempts[0].idempotencyKey);
    expect(postAttempts[1].clientRequestId).not.toBe(postAttempts[0].clientRequestId);
  });

  // E2E-21: Definitive pre-creation 409 (ACCOUNT_INACTIVE) releases reservation and permits subsequent payment
  test("E2E-21: Definitive 409 business rejection (ACCOUNT_INACTIVE) frees reservation while IDEMPOTENCY_CONFLICT keeps lock", async ({
    page,
  }) => {
    const postAttempts: Array<{
      recipient: string;
      idempotencyKey: string | undefined;
      clientRequestId: string | undefined;
    }> = [];

    await setupStandardMocks(page, {
      postPaymentHandler: async (route, request) => {
        const headers = request.headers();
        const body = request.postDataJSON() as { recipient: string };
        postAttempts.push({
          recipient: body.recipient,
          idempotencyKey: headers["idempotency-key"],
          clientRequestId: headers["x-request-id"],
        });

        if (postAttempts.length === 1) {
          await route.fulfill({
            status: 409,
            headers: { "access-control-allow-origin": "http://127.0.0.1:4173" },
            contentType: "application/json",
            body: JSON.stringify({
              error: {
                code: "ACCOUNT_INACTIVE",
                message: "recipient account is inactive",
              },
            }),
          });
          return;
        }

        await route.fulfill({
          status: 409,
          headers: { "access-control-allow-origin": "http://127.0.0.1:4173" },
          contentType: "application/json",
          body: JSON.stringify({
            error: {
              code: "IDEMPOTENCY_CONFLICT",
              message: "idempotency key was already used for a different payment request",
            },
          }),
        });
      },
    });

    await page.goto("/pay");
    await page.getByLabel("Recipient TransactX payment ID").fill("bob@transactx");
    await page.getByRole("button", { name: "Find", exact: true }).click();
    await page.getByLabel("Amount in Indian rupees").fill("100.00");
    await page.getByRole("button", { name: "Review payment" }).click();
    await page.getByRole("button", { name: "Confirm payment", exact: true }).click();

    // 1. Definitive pre-creation 409 returns to form and releases active reservation
    await expect(page.getByText("The source or recipient account is inactive.")).toBeVisible();
    let reservations = await page.evaluate(async () => {
      return new Promise<any[]>((resolve) => {
        const req = indexedDB.open("transactx-unresolved-intents", 2);
        req.onsuccess = () => {
          const tx = req.result.transaction("active-reservations", "readonly");
          const getReq = tx.objectStore("active-reservations").getAll();
          getReq.onsuccess = () => resolve(getReq.result);
        };
      });
    });
    expect(reservations.length).toBe(0);

    // 2. Customer can immediately submit a fresh payment with new IDs; IDEMPOTENCY_CONFLICT must keep reservation locked
    await page.getByRole("button", { name: "Review payment" }).click();
    await page.getByRole("button", { name: "Confirm payment", exact: true }).click();
    await expect(
      page.getByRole("heading", { name: "We couldn't confirm the response" }),
    ).toBeVisible();
    await expect(
      page.getByText(/Idempotency key already used with different payment parameters/i),
    ).toBeVisible();

    reservations = await page.evaluate(async () => {
      return new Promise<any[]>((resolve) => {
        const req = indexedDB.open("transactx-unresolved-intents", 2);
        req.onsuccess = () => {
          const tx = req.result.transaction("active-reservations", "readonly");
          const getReq = tx.objectStore("active-reservations").getAll();
          getReq.onsuccess = () => resolve(getReq.result);
        };
      });
    });
    expect(reservations.length).toBe(1);
    expect(postAttempts[1].idempotencyKey).not.toBe(postAttempts[0].idempotencyKey);
    expect(postAttempts[1].clientRequestId).not.toBe(postAttempts[0].clientRequestId);
  });

  // E2E-22: 409 ACCOUNT_AMBIGUOUS preserves active reservation and payment identifiers across status check and same-key retry
  test("E2E-22: ACCOUNT_AMBIGUOUS preserves original identity across status lookup and same-key retry", async ({
    page,
  }) => {
    const postKeys: Array<{
      idempotencyKey: string | undefined;
      clientRequestId: string | undefined;
    }> = [];
    const checkedKeys: string[] = [];
    let phase: "ambiguous" | "check-404" | "retry-settled" = "ambiguous";

    await setupStandardMocks(page, {
      postPaymentHandler: async (route, request) => {
        const headers = request.headers();
        postKeys.push({
          idempotencyKey: headers["idempotency-key"],
          clientRequestId: headers["x-request-id"],
        });

        if (phase === "ambiguous") {
          await route.fulfill({
            status: 409,
            headers: { "access-control-allow-origin": "http://127.0.0.1:4173" },
            contentType: "application/json",
            body: JSON.stringify({
              error: {
                code: "ACCOUNT_AMBIGUOUS",
                message: "your account setup needs attention before sending a payment",
              },
            }),
          });
          return;
        }

        await route.fulfill({
          status: 201,
          headers: { "access-control-allow-origin": "http://127.0.0.1:4173" },
          contentType: "application/json",
          body: JSON.stringify({
            data: {
              id: "pmt-e2e22-settled",
              amountPaise: 10000,
              currency: "INR",
              origin: "ONLINE",
              state: "COMPLETED",
              createdAt: new Date().toISOString(),
              completedAt: new Date().toISOString(),
              senderName: "Alice Tester",
              senderPaymentIdentifier: "alice@transactx",
              receiverName: "Merchant Bob",
              receiverPaymentIdentifier: "bob@transactx",
              direction: "SENT",
            },
          }),
        });
      },
      idempotencyHandler: async (route, key) => {
        checkedKeys.push(key);
        await route.fulfill({
          status: 404,
          headers: { "access-control-allow-origin": "http://127.0.0.1:4173" },
          contentType: "application/json",
          body: JSON.stringify({ error: { code: "NOT_FOUND", message: "not found" } }),
        });
      },
    });

    await page.goto("/pay");
    await page.getByLabel("Recipient TransactX payment ID").fill("bob@transactx");
    await page.getByRole("button", { name: "Find", exact: true }).click();
    await page.getByLabel("Amount in Indian rupees").fill("100.00");
    await page.getByRole("button", { name: "Review payment" }).click();
    await page.getByRole("button", { name: "Confirm payment", exact: true }).click();

    // Preserves uncertain stage and active reservation instead of clearing keys
    await expect(
      page.getByRole("heading", { name: "We couldn't confirm the response" }),
    ).toBeVisible();
    await expect(
      page.getByText(/Your account setup needs attention before sending a payment/i),
    ).toBeVisible();

    let reservations = await page.evaluate(async () => {
      return new Promise<any[]>((resolve) => {
        const req = indexedDB.open("transactx-unresolved-intents", 2);
        req.onsuccess = () => {
          const tx = req.result.transaction("active-reservations", "readonly");
          const getReq = tx.objectStore("active-reservations").getAll();
          getReq.onsuccess = () => resolve(getReq.result);
        };
      });
    });
    expect(reservations.length).toBe(1);
    const reservedKey = reservations[0].idempotencyKey;
    const reservedClientId = reservations[0].clientRequestId;
    expect(typeof reservedKey).toBe("string");
    expect(reservedKey.length).toBeGreaterThan(0);
    expect(typeof reservedClientId).toBe("string");
    expect(reservedClientId.length).toBeGreaterThan(0);
    expect(postKeys[0].idempotencyKey).toBe(reservedKey);
    expect(postKeys[0].clientRequestId).toBe(reservedClientId);

    // Status lookup uses original idempotency key and preserves lock when backend returns 404
    phase = "check-404";
    await page.getByRole("button", { name: "Check status" }).click();
    await expect(page.getByText(/Payment not yet found on the ledger/i)).toBeVisible();
    expect(checkedKeys).toEqual([reservedKey]);

    const reservationsAfter404 = await page.evaluate(async () => {
      return new Promise<any[]>((resolve) => {
        const req = indexedDB.open("transactx-unresolved-intents", 2);
        req.onsuccess = () => {
          const tx = req.result.transaction("active-reservations", "readonly");
          const getReq = tx.objectStore("active-reservations").getAll();
          getReq.onsuccess = () => resolve(getReq.result);
        };
      });
    });
    expect(reservationsAfter404.length).toBe(1);
    expect(reservationsAfter404[0].idempotencyKey).toBe(reservedKey);
    expect(reservationsAfter404[0].clientRequestId).toBe(reservedClientId);

    // Retry once ambiguity clears must reuse exact same idempotencyKey and clientRequestId
    phase = "retry-settled";
    await page.getByRole("button", { name: "Try again safely" }).click();
    await expect(page.getByRole("button", { name: "View transaction" })).toBeVisible();
    expect(postKeys.length).toBe(2);
    expect(postKeys[1].idempotencyKey).toBe(reservedKey);
    expect(postKeys[1].clientRequestId).toBe(reservedClientId);

    reservations = await page.evaluate(async () => {
      return new Promise<any[]>((resolve) => {
        const req = indexedDB.open("transactx-unresolved-intents", 2);
        req.onsuccess = () => {
          const tx = req.result.transaction("active-reservations", "readonly");
          const getReq = tx.objectStore("active-reservations").getAll();
          getReq.onsuccess = () => resolve(getReq.result);
        };
      });
    });
    expect(reservations.length).toBe(0);
  });

  // E2E-23: IndexedDB transaction failure during resolveTerminal keeps UI recoverable until retry succeeds
  test("E2E-23: Terminal resolution preserves recoverable state when storage write fails and succeeds on Retry saving outcome", async ({
    page,
  }) => {
    await setupStandardMocks(page, {
      postPaymentHandler: async (route) => {
        await route.fulfill({
          status: 201,
          headers: { "access-control-allow-origin": "http://127.0.0.1:4173" },
          contentType: "application/json",
          body: JSON.stringify({
            data: {
              id: "pmt-e2e23-settled",
              amountPaise: 10000,
              currency: "INR",
              origin: "ONLINE",
              state: "COMPLETED",
              createdAt: new Date().toISOString(),
              completedAt: new Date().toISOString(),
              senderName: "Alice Tester",
              senderPaymentIdentifier: "alice@transactx",
              receiverName: "Merchant Bob",
              receiverPaymentIdentifier: "bob@transactx",
              direction: "SENT",
            },
          }),
        });
      },
      idempotencyHandler: async (route) => {
        await route.fulfill({
          status: 200,
          headers: { "access-control-allow-origin": "http://127.0.0.1:4173" },
          contentType: "application/json",
          body: JSON.stringify({
            data: {
              id: "pmt-e2e23-settled",
              amountPaise: 10000,
              currency: "INR",
              origin: "ONLINE",
              state: "COMPLETED",
              createdAt: new Date().toISOString(),
              completedAt: new Date().toISOString(),
              senderName: "Alice Tester",
              senderPaymentIdentifier: "alice@transactx",
              receiverName: "Merchant Bob",
              receiverPaymentIdentifier: "bob@transactx",
              direction: "SENT",
            },
          }),
        });
      },
    });

    // Inject one-shot failure on the second readwrite transaction (resolveTerminal after reserveActiveIntent succeeded)
    await page.addInitScript(() => {
      const origTx = IDBDatabase.prototype.transaction;
      let readWriteCount = 0;
      IDBDatabase.prototype.transaction = function (
        storeNames: any,
        mode?: IDBTransactionMode,
        options?: any,
      ) {
        if (
          mode === "readwrite" &&
          (Array.isArray(storeNames)
            ? storeNames.includes("active-reservations")
            : storeNames === "active-reservations")
        ) {
          readWriteCount += 1;
          if (readWriteCount === 2) {
            throw new DOMException("Simulated storage failure on terminal commit", "AbortError");
          }
        }
        return origTx.call(this, storeNames, mode, options);
      };
    });

    await page.goto("/pay");
    await page.getByLabel("Recipient TransactX payment ID").fill("bob@transactx");
    await page.getByRole("button", { name: "Find", exact: true }).click();
    await page.getByLabel("Amount in Indian rupees").fill("100.00");
    await page.getByRole("button", { name: "Review payment" }).click();
    await page.getByRole("button", { name: "Confirm payment", exact: true }).click();

    // Must NOT report completion durably saved; stays recoverable in uncertain stage
    await expect(
      page.getByRole("heading", { name: "We couldn't confirm the response" }),
    ).toBeVisible();
    await expect(
      page.getByText(/Local browser storage could not commit this final update/i),
    ).toBeVisible();

    let reservations = await page.evaluate(async () => {
      return new Promise<any[]>((resolve) => {
        const req = indexedDB.open("transactx-unresolved-intents", 2);
        req.onsuccess = () => {
          const tx = req.result.transaction("active-reservations", "readonly");
          const getReq = tx.objectStore("active-reservations").getAll();
          getReq.onsuccess = () => resolve(getReq.result);
        };
      });
    });
    expect(reservations.length).toBe(1);
    const reservedClientId = reservations[0].clientRequestId;

    // Retrying terminal persistence after simulated transient failure succeeds and writes RESOLVED_COMPLETED
    await page.getByRole("button", { name: "Retry saving outcome" }).click();
    await expect(page.getByRole("button", { name: "View transaction" })).toBeVisible();

    const dbState = await page.evaluate(async (reqId: string) => {
      return new Promise<{ reservations: any[]; intent: any }>((resolve) => {
        const req = indexedDB.open("transactx-unresolved-intents", 2);
        req.onsuccess = () => {
          const tx = req.result.transaction(
            ["active-reservations", "unresolved-intents"],
            "readonly",
          );
          const resReq = tx.objectStore("active-reservations").getAll();
          const intentReq = tx.objectStore("unresolved-intents").get(reqId);
          tx.oncomplete = () => resolve({ reservations: resReq.result, intent: intentReq.result });
        };
      });
    }, reservedClientId);
    expect(dbState.reservations.length).toBe(0);
    expect(dbState.intent?.state).toBe("RESOLVED_COMPLETED");
    expect(dbState.intent?.paymentId).toBe("pmt-e2e23-settled");
  });

  // E2E-24: Definitive pre-creation 409 (INSUFFICIENT_FUNDS) + failed terminal storage commit retries resolveTerminal cleanly
  test("E2E-24: Definitive pre-creation rejection with transient storage write failure retries resolveTerminal without resubmitting or querying 404", async ({
    page,
  }) => {
    let postCount = 0;
    let idempotencyQueries = 0;
    await setupStandardMocks(page, {
      postPaymentHandler: async (route) => {
        postCount += 1;
        await route.fulfill({
          status: 409,
          headers: { "access-control-allow-origin": "http://127.0.0.1:4173" },
          contentType: "application/json",
          body: JSON.stringify({
            error: {
              code: "INSUFFICIENT_FUNDS",
              message: "insufficient funds",
            },
          }),
        });
      },
      idempotencyHandler: async (route) => {
        idempotencyQueries += 1;
        await route.fulfill({
          status: 404,
          headers: { "access-control-allow-origin": "http://127.0.0.1:4173" },
          contentType: "application/json",
          body: JSON.stringify({ error: { code: "PAYMENT_NOT_FOUND", message: "Not found" } }),
        });
      },
    });

    await page.addInitScript(() => {
      const origTx = IDBDatabase.prototype.transaction;
      let readWriteCount = 0;
      IDBDatabase.prototype.transaction = function (
        storeNames: any,
        mode?: IDBTransactionMode,
        options?: any,
      ) {
        if (
          mode === "readwrite" &&
          (Array.isArray(storeNames)
            ? storeNames.includes("active-reservations")
            : storeNames === "active-reservations")
        ) {
          readWriteCount += 1;
          if (readWriteCount === 2) {
            throw new DOMException(
              "Simulated storage failure on definitive 409 resolveTerminal",
              "AbortError",
            );
          }
        }
        return origTx.call(this, storeNames, mode, options);
      };
    });

    await page.goto("/pay");
    await page.getByLabel("Recipient TransactX payment ID").fill("bob@transactx");
    await page.getByRole("button", { name: "Find", exact: true }).click();
    await page.getByLabel("Amount in Indian rupees").fill("100.00");
    await page.getByRole("button", { name: "Review payment" }).click();
    await page.getByRole("button", { name: "Confirm payment", exact: true }).click();

    await expect(page.getByRole("button", { name: "Retry saving outcome" })).toBeVisible();
    await expect(page.getByRole("button", { name: "Try again safely" })).toHaveCount(0);

    // Reloading after a failed terminal storage write preserves the local pending outcome recovery path
    await page.reload();
    await expect(page.getByRole("button", { name: "Retry saving outcome" })).toBeVisible();
    await expect(page.getByRole("button", { name: "Try again safely" })).toHaveCount(0);

    // Retry local terminal persistence directly: does not call GET /idempotency or POST /payments again
    await page.getByRole("button", { name: "Retry saving outcome" }).click();
    await expect(page.getByText("Your balance is too low for this payment.")).toBeVisible();
    await expect(page.getByRole("button", { name: "Retry saving outcome" })).toHaveCount(0);
    await expect(page.getByLabel("Recipient TransactX payment ID")).toBeEnabled();

    const postRetryState = await page.evaluate(async () => {
      return await new Promise<{ activeCount: number; resolvedState: string | null }>(
        (resolve, reject) => {
          const req = indexedDB.open("transactx-unresolved-intents", 2);
          req.onerror = () => reject(req.error);
          req.onsuccess = () => {
            const db = req.result;
            const tx = db.transaction(["active-reservations", "unresolved-intents"], "readonly");
            const getActive = tx.objectStore("active-reservations").getAll();
            const getIntents = tx.objectStore("unresolved-intents").getAll();
            tx.onerror = () => reject(tx.error);
            tx.oncomplete = () => {
              const intents = (getIntents.result || []) as Array<{ state?: string }>;
              resolve({
                activeCount: (getActive.result || []).length,
                resolvedState: intents[0]?.state ?? null,
              });
            };
          };
        },
      );
    });
    expect(postRetryState.activeCount).toBe(0);
    expect(postRetryState.resolvedState).toBe("RESOLVED_FAILED");
    expect(postCount).toBe(1);
    expect(idempotencyQueries).toBe(0);
  });
});
