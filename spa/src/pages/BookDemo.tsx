import { useState, type FormEvent } from 'react';
import { Link } from 'react-router-dom';
import { CalendarDays, CheckCircle2, Clock, Video } from 'lucide-react';
import { Navbar } from '../components/Navbar';
import { Footer } from '../components/Footer';
import { Alert, Button, Input, Label, Textarea } from '../components/ui';
import { useBrowserValue } from '../hooks/useBrowserValue';
import { HttpError, httpClient } from '../services/http';
import { trackDiscoveryRequest } from '../lib/analytics';
import styles from './BookDemo.module.css';

const AGENDA = [
  ['00–15 min', 'Business discovery', 'Understand your operations, challenges and repetitive work.'],
  ['15–25 min', 'AI opportunity assessment', 'Identify useful automation opportunities and where they could deliver value.'],
  ['25–45 min', 'Live solution build', 'Use Ila to demonstrate an agent or workflow tailored to your business.'],
  ['45–55 min', 'Testing and demonstration', 'Explore the proposed solution with realistic examples.'],
  ['55–60 min', 'Implementation roadmap', 'Discuss feasibility, indicative pricing and practical next steps.'],
] as const;

interface SubmissionResponse {
  success: boolean;
  message: string;
}

export function BookDemo() {
  const ready = useBrowserValue(() => true, false);
  const [submitting, setSubmitting] = useState(false);
  const [submitted, setSubmitted] = useState(false);
  const [error, setError] = useState('');

  const submit = async (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault();
    if (!ready || submitting || submitted) return;
    const fields = new FormData(event.currentTarget);
    const value = (name: string) => String(fields.get(name) ?? '').trim();
    const name = value('name');
    const company = value('company');
    const industry = value('industry');
    const challenge = value('challenge');
    if (!name || !company || !industry || challenge.length < 20) {
      setError('Please complete your name, company, industry and describe your challenge in at least 20 characters.');
      return;
    }

    setSubmitting(true);
    setError('');
    try {
      const response = await httpClient.post<SubmissionResponse>('/contact/submit', {
        type: 'sales',
        subject: 'AI discovery session request',
        email: value('email'),
        description: [
          'Request for a free 60-minute AI discovery session',
          'Name: ' + name,
          'Company: ' + company,
          'Website: ' + (value('website') || 'Not provided'),
          'Industry: ' + industry,
          'Business challenge:',
          challenge,
        ].join('\n'),
      }, { skipAuth: true });
      if (!response.success) {
        setError(response.message || 'We could not record your request. Please try again.');
        return;
      }
      setSubmitted(true);
    } catch (err) {
      setError(err instanceof HttpError ? err.message : 'We could not send your request. Please try again.');
      return;
    } finally {
      setSubmitting(false);
    }
    trackDiscoveryRequest();
  };

  return <>
    <Navbar />
    <main className={styles.page}>
      <div className={styles.wrap}>
        <header className={styles.intro}>
          <span className={styles.eyebrow}>Free AI discovery session</span>
          <h1>Bring a business challenge.<br />Let's explore what AI can do.</h1>
          <p>Spend an hour with Innomight Labs exploring your business and seeing how AI agents and automation can solve a real problem, without any commitment.</p>
          <div className={styles.meta}>
            <span><Clock aria-hidden="true" /> 60 minutes</span>
            <span><Video aria-hidden="true" /> Online session</span>
            <span><CheckCircle2 aria-hidden="true" /> Free, no obligation</span>
          </div>
        </header>
        <div className={styles.columns}>
          <section aria-labelledby="session-agenda" className={styles.agenda}>
            <h2 id="session-agenda">What we'll do together</h2>
            <ol className={styles.timeline}>
              {AGENDA.map(([time, title, detail]) => <li key={time}>
                <span className={styles.time}>{time}</span>
                <div><h3>{title}</h3><p>{detail}</p></div>
              </li>)}
            </ol>
            <p className={styles.takeaway}>Leave with a clearer view of what is worth automating and a proposed way forward.</p>
          </section>
          <section aria-labelledby="request-heading" className={styles.panel}>
            <h2 id="request-heading"><CalendarDays aria-hidden="true" /> Request your free session</h2>
            {submitted ? <div className={styles.success} role="status">
              <CheckCircle2 aria-hidden="true" />
              <h3>Request received</h3>
              <p>Thank you. We'll contact you within two working days to agree a time for your 60-minute session. Your appointment is not confirmed yet.</p>
              <Button asChild variant="outline"><Link to="/">Back to home</Link></Button>
            </div> : <>
              <p className={styles.introCopy}>Tell us a little about your business so we can prepare. We'll be in touch to arrange a suitable time.</p>
              {error && <Alert variant="error">{error} <a href="mailto:hello@innomightlabs.com">Email us instead</a>.</Alert>}
              <form inert={!ready} onSubmit={submit}>
                <fieldset disabled={submitting} className={styles.fields}>
                  <div className={styles.field}><Label htmlFor="demo-name">Full name</Label><Input id="demo-name" name="name" autoComplete="name" required maxLength={120} /></div>
                  <div className={styles.field}><Label htmlFor="demo-email">Business email</Label><Input id="demo-email" name="email" type="email" autoComplete="email" required maxLength={254} /></div>
                  <div className={styles.field}><Label htmlFor="demo-company">Company name</Label><Input id="demo-company" name="company" autoComplete="organization" required maxLength={160} /></div>
                  <div className={styles.field}><Label htmlFor="demo-website">Company website (optional)</Label><Input id="demo-website" name="website" autoComplete="url" placeholder="www.example.com" maxLength={300} /></div>
                  <div className={styles.field}><Label htmlFor="demo-industry">Industry</Label><Input id="demo-industry" name="industry" placeholder="e.g. recruitment, property, retail" required maxLength={120} /></div>
                  <div className={styles.field}><Label htmlFor="demo-challenge">What would you like to automate?</Label><Textarea id="demo-challenge" name="challenge" required minLength={20} maxLength={3000} rows={4} placeholder="Describe a repetitive task, customer enquiry or business process..." /></div>
                  <Button type="submit" disabled={!ready || submitting}>{submitting ? 'Sending request…' : 'Request my free session'}</Button>
                  <p className={styles.privacy}>Please don't include confidential information. We use these details to arrange your session. <Link to="/legal/privacy">Privacy policy</Link>.</p>
                </fieldset>
              </form>
            </>}
          </section>
        </div>
      </div>
    </main>
    <Footer />
  </>;
}
