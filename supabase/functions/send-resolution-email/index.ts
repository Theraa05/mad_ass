import { createClient } from "npm:@supabase/supabase-js@2";
import nodemailer from "npm:nodemailer@9";

type Outcome = "sent" | "failed" | "unknown";

function sameSecret(actual: string, expected: string): boolean {
  if (actual.length !== expected.length) return false;

  let difference = 0;

  for (let i = 0; i < expected.length; i++) {
    difference |= actual.charCodeAt(i) ^ expected.charCodeAt(i);
  }

  return difference === 0;
}

function validEmail(value: unknown): value is string {
  return typeof value === "string" &&
    value.length <= 254 &&
    /^[^\s@<>,;"\\]+@[^\s@<>,;"\\]+\.[^\s@<>,;"\\]+$/.test(value);
}

function adminKey(): string {
  const named = Deno.env.get("SUPABASE_SECRET_KEYS");

  if (named) {
    const key = JSON.parse(named).default;

    if (typeof key === "string" && key) {
      return key;
    }
  }

  return Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ??
    Deno.env.get("SUPABASE_SECRET_KEY") ??
    "";
}

function mailFailure(
  error: unknown,
): { status: Outcome; message: string } {
  const e = error as {
    code?: string;
    responseCode?: number;
  };

  if (e?.code === "EAUTH") {
    return {
      status: "failed",
      message:
        "Gmail login rejected. Check GMAIL_ADDRESS and its app password.",
    };
  }

  if (
    e?.responseCode &&
    e.responseCode >= 400 &&
    e.responseCode <= 599
  ) {
    return {
      status: "failed",
      message: `Gmail rejected the message (SMTP ${e.responseCode}).`,
    };
  }

  return {
    status: "unknown",
    message: "SMTP result unclear. Check the inbox before retrying.",
  };
}

export async function handleRequest(req: Request): Promise<Response> {
  const reply = (body: unknown, status = 200) =>
    Response.json(body, { status });

  if (req.method !== "POST") {
    return reply({ error: "POST required." }, 405);
  }

  const secret = Deno.env.get("EMAIL_WEBHOOK_SECRET") ?? "";

  if (secret.length < 32) {
    return reply({
      error: "Email worker secret is not configured.",
    }, 503);
  }

  if (
    !sameSecret(
      req.headers.get("x-email-worker-secret") ?? "",
      secret,
    )
  ) {
    return reply({ error: "Unauthorized." }, 401);
  }

  let body: {
    job_id?: number;
    action?: string;
  };

  try {
    const text = await req.text();

    if (text.length > 1000) {
      return reply({ error: "Request too large." }, 400);
    }

    const parsed = JSON.parse(text);

    if (
      !parsed ||
      typeof parsed !== "object" ||
      Array.isArray(parsed)
    ) {
      return reply({ error: "JSON object required." }, 400);
    }

    body = parsed;
  } catch {
    return reply({ error: "Invalid JSON." }, 400);
  }

  const testing = body.action === "test";

  if (
    !testing &&
    (
      !Number.isSafeInteger(body.job_id) ||
      (body.job_id ?? 0) < 1
    )
  ) {
    return reply({ error: "A valid job_id is required." }, 400);
  }

  const gmail = (Deno.env.get("GMAIL_ADDRESS") ?? "")
    .trim()
    .toLowerCase();

  const password = (Deno.env.get("GMAIL_APP_PASSWORD") ?? "")
    .replace(/\s/g, "");

  if (!validEmail(gmail) || password.length !== 16) {
    return reply({
      error:
        "Set GMAIL_ADDRESS and the 16-character GMAIL_APP_PASSWORD in Secrets.",
    }, 503);
  }

  const transport = nodemailer.createTransport({
    host: "smtp.gmail.com",
    port: 465,
    secure: true,
    auth: {
      user: gmail,
      pass: password,
    },
    connectionTimeout: 15000,
    greetingTimeout: 10000,
    socketTimeout: 25000,
    dnsTimeout: 10000,
    disableFileAccess: true,
    disableUrlAccess: true,
    logger: false,
    debug: false,
  });

  // Setup tests can send only to your configured Gmail account.
  if (testing) {
    try {
      const info = await transport.sendMail({
        from: {
          name: "MYREPAIR",
          address: gmail,
        },
        to: {
          address: gmail,
        },
        subject: "MYREPAIR email setup test",
        text:
          "Your MYREPAIR Gmail sender is working. Approved repair notices will go to the reporter's registered email.",
      });

      if (!info.accepted?.length) {
        return reply({
          error: "Gmail did not accept the test.",
        }, 502);
      }

      return reply({
        status: "accepted",
        message: "Check your Gmail inbox and Spam folder.",
      });
    } catch (error) {
      return reply(mailFailure(error), 502);
    } finally {
      transport.close();
    }
  }

  try {
    const url = Deno.env.get("SUPABASE_URL") ?? "";
    const key = adminKey();

    if (!url || !key) {
      return reply({
        error: "Supabase server credentials are unavailable.",
      }, 503);
    }

    const db = createClient(url, key, {
      auth: {
        persistSession: false,
        autoRefreshToken: false,
      },
      global: {
        fetch: (input, init) =>
          fetch(input, {
            ...init,
            signal: AbortSignal.timeout(10000),
          }),
      },
    });

    const token = crypto.randomUUID();

    const { data: job, error } = await db.rpc(
      "claim_resolution_email",
      {
        p_job_id: body.job_id,
        p_claim_token: token,
      },
    );

    if (error) {
      return reply({
        error: "Could not claim the queued email.",
      }, 503);
    }

    if (!job) {
      return reply({
        status: "skipped",
        message: "Already claimed, completed, or disabled.",
      });
    }

    let status: Outcome = "failed";
    let messageId: string | null = null;
    let failure: string | null =
      "The reporter email address is invalid.";

    if (validEmail(job.recipient)) {
      try {
        const info = await transport.sendMail({
          from: {
            name: "MYREPAIR",
            address: gmail,
          },
          to: {
            address: job.recipient,
          },
          envelope: {
            from: gmail,
            to: [job.recipient],
          },
          subject: String(job.subject).replace(/[\r\n]/g, " "),
          text: String(job.body),
          messageId: `<myrepair-resolution-${job.id}@gmail.com>`,
        });

        const accepted = info.accepted?.some(
          (address: string) =>
            String(address).toLowerCase() ===
              job.recipient.toLowerCase(),
        );

        status = accepted ? "sent" : "failed";
        messageId = info.messageId ?? null;
        failure = accepted
          ? null
          : "Gmail did not accept the reporter address.";
      } catch (error) {
        const outcome = mailFailure(error);
        status = outcome.status;
        failure = outcome.message;
      }
    }

    // Retry the database acknowledgement without sending again.
    for (let attempt = 0; attempt < 2; attempt++) {
      try {
        const result = await db.rpc(
          "finish_resolution_email",
          {
            p_job_id: job.id,
            p_claim_token: token,
            p_status: status,
            p_message_id: messageId,
            p_error: failure,
          },
        );

        if (!result.error && result.data === true) {
          return reply(
            {
              job_id: job.id,
              status,
            },
            status === "sent" ? 200 : 502,
          );
        }
      } catch {
        // Repeating this acknowledgement is safe.
      }
    }

    return reply({
      error:
        "Email outcome could not be recorded. Check the inbox and job status before retrying.",
    }, 503);
  } catch {
    return reply({
      error:
        "Email worker could not complete. Check the job status and Edge Function logs.",
    }, 503);
  } finally {
    transport.close();
  }
}

Deno.serve(handleRequest);