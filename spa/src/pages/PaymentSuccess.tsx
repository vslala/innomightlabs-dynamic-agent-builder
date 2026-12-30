import { useEffect, useState } from 'react';
import { Navbar } from '../components/Navbar';
import { Footer } from '../components/Footer';
import { httpClient } from '../services/http';
import styles from './PaymentResult.module.css';
import { trackSubscribeConversion } from '../lib/analytics';

type CheckoutSessionResponse = {
  email: string;
  subscription_status?: string | null;
};

type SubscriptionStatusResponse = {
  tier: string;
  status?: string | null;
  current_period_end?: string | null;
  is_active: boolean;
};

const sleep = (ms: number) => new Promise((resolve) => setTimeout(resolve, ms));

export function PaymentSuccess() {
  const [sessionId] = useState(() => new URLSearchParams(window.location.search).get('session_id'));
  const [status, setStatus] = useState('Confirming payment...');
  const [email, setEmail] = useState<string | null>(null);
  const [tier, setTier] = useState<string | null>(null);
  const [error, setError] = useState<string | null>(
    sessionId ? null : 'Missing checkout session. Please contact support.',
  );

  useEffect(() => {
    let active = true;
    if (!sessionId) return;

    const pollSubscription = async () => {
      for (let attempt = 0; attempt < 8; attempt += 1) {
        const subscription = await httpClient.get<SubscriptionStatusResponse>(
          '/payments/stripe/subscription/status'
        );
        if (subscription.is_active) {
          return subscription;
        }
        await sleep(1500);
      }
      return null;
    };

    const confirmPayment = async () => {
      try {
        const session = await httpClient.get<CheckoutSessionResponse>(`/payments/stripe/session/${sessionId}`);
        if (!active) {
          return;
        }
        trackSubscribeConversion(sessionId);
        setEmail(session.email);
        setStatus('Syncing your subscription...');

        const subscription = await pollSubscription();
        if (!active) {
          return;
        }
        if (subscription) {
          setTier(subscription.tier);
          setStatus('Subscription activated.');
        } else {
          setStatus('Payment confirmed. Subscription will appear shortly.');
        }
      } catch {
        if (!active) {
          return;
        }
        setError('We could not confirm the payment. Please try again.');
      }
    };

    confirmPayment();

    return () => {
      active = false;
    };
  }, [sessionId]);

  return (
    <>
      <Navbar />
      <main className={styles.page}>
        <div className={styles.card}>
          <h1 className={styles.title}>
            Payment <span className="gradient-text">successful</span>
          </h1>
          {error ? (
            <p className={styles.subtitle}>{error}</p>
          ) : (
            <p className={styles.subtitle}>
              {status}
              {tier ? ` You are now on the ${tier} plan.` : ''}
              {email ? ` Signed in as ${email}.` : ''}
            </p>
          )}
          <div className={styles.actions}>
            <a href="/dashboard" className={styles.primary}>
              Go to Dashboard
            </a>
            <a href="/pricing" className={styles.secondary}>
              Back to Pricing
            </a>
          </div>
        </div>
      </main>
      <Footer />
    </>
  );
}
