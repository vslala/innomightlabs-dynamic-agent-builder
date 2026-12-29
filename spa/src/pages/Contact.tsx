import { useState } from 'react';
import { useSearchParams } from 'react-router-dom';
import { Send, CheckCircle, AlertCircle } from 'lucide-react';
import { Navbar } from '../components/Navbar';
import { Footer } from '../components/Footer';
import {
  Button,
  Input,
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
  Textarea,
} from '../components/ui';
import { httpClient, HttpError } from '../services/http';
import { useBrowserValue } from '../hooks/useBrowserValue';

interface ContactFormData {
  type: string;
  subject: string;
  email: string;
  description: string;
}

interface SubmissionResponse {
  success: boolean;
  message: string;
}

const CONTACT_TYPES: Record<string, string> = {
  sales: 'Sales / Enterprise',
  support: 'Support Question',
  feedback: 'Product Feedback',
  'bug-report': 'Bug Report',
  'feature-request': 'Feature Request',
};

export function Contact() {
  // Links such as the Enterprise plan's "Contact Sales" preselect a type with ?type=.
  const [searchParams] = useSearchParams();
  const ready = useBrowserValue(() => true, false);
  const requestedType = searchParams.get('type');
  const initialType = requestedType && Object.hasOwn(CONTACT_TYPES, requestedType) ? requestedType : 'support';

  const [formData, setFormData] = useState<ContactFormData>({
    type: initialType,
    subject: '',
    email: '',
    description: '',
  });

  const [isSubmitting, setIsSubmitting] = useState(false);
  const [submitStatus, setSubmitStatus] = useState<{
    type: 'success' | 'error' | null;
    message: string;
  }>({ type: null, message: '' });

  const handleSubmit = async (e: React.FormEvent) => {
    e.preventDefault();
    setIsSubmitting(true);
    setSubmitStatus({ type: null, message: '' });

    try {
      const response = await httpClient.post<SubmissionResponse>(
        '/contact/submit',
        formData,
        { skipAuth: true }
      );

      setSubmitStatus({
        type: 'success',
        message: response.message,
      });

      // Reset form
      setFormData({
        type: initialType,
        subject: '',
        email: '',
        description: '',
      });
    } catch (error) {
      // The API says why: how long to wait before writing again, or where to email instead.
      const errorMessage = error instanceof HttpError ? error.message : 'Failed to submit. Please try again later.';
      setSubmitStatus({
        type: 'error',
        message: errorMessage,
      });
    } finally {
      setIsSubmitting(false);
    }
  };

  const handleChange = (
    e: React.ChangeEvent<HTMLInputElement | HTMLTextAreaElement>
  ) => {
    const { name, value } = e.target;
    setFormData((prev) => ({ ...prev, [name]: value }));
  };

  const handleFieldChange = (name: keyof ContactFormData, value: string) => {
    setFormData((prev) => ({ ...prev, [name]: value }));
  };

  return (
    <>
      <Navbar />
      <div style={{
        minHeight: '100vh',
        background: 'linear-gradient(135deg, var(--bg-sidebar) 0%, var(--bg-dark) 50%, var(--bg-secondary) 100%)',
        paddingTop: '120px',
        paddingBottom: '80px',
      }}>
        <div style={{ maxWidth: '900px', margin: '0 auto', padding: '0 24px' }}>
          {/* Header */}
          <div style={{ textAlign: 'center', marginBottom: '48px' }}>
            <h1 style={{
              fontSize: '3rem',
              fontWeight: 800,
              background: 'linear-gradient(135deg, var(--gradient-start) 0%, var(--gradient-mid) 50%, var(--gradient-end) 100%)',
              WebkitBackgroundClip: 'text',
              WebkitTextFillColor: 'transparent',
              backgroundClip: 'text',
              marginBottom: '16px',
            }}>
              Get in Touch
            </h1>
            <p style={{ fontSize: '1.125rem', color: '#94a3b8', lineHeight: 1.6 }}>
              Have questions, feedback, or found a bug? We'd love to hear from you!
            </p>
          </div>

          {/* Success Message */}
          {submitStatus.type === 'success' && (
            <div style={{
              marginBottom: '24px',
              background: 'rgba(34, 197, 94, 0.1)',
              border: '1px solid rgba(34, 197, 94, 0.3)',
              borderRadius: '12px',
              padding: '16px',
              display: 'flex',
              alignItems: 'flex-start',
            }}>
              <CheckCircle style={{ width: '20px', height: '20px', color: '#22c55e', marginTop: '2px', marginRight: '12px', flexShrink: 0 }} />
              <div>
                <p style={{ color: '#86efac', fontWeight: 600, marginBottom: '4px' }}>
                  Thank you for your submission!
                </p>
                <p style={{ color: '#bbf7d0', fontSize: '0.875rem' }}>
                  {submitStatus.message}
                </p>
              </div>
            </div>
          )}

          {/* Error Message */}
          {submitStatus.type === 'error' && (
            <div style={{
              marginBottom: '24px',
              background: 'rgba(239, 68, 68, 0.1)',
              border: '1px solid rgba(239, 68, 68, 0.3)',
              borderRadius: '12px',
              padding: '16px',
              display: 'flex',
              alignItems: 'flex-start',
            }}>
              <AlertCircle style={{ width: '20px', height: '20px', color: '#ef4444', marginTop: '2px', marginRight: '12px', flexShrink: 0 }} />
              <div>
                <p style={{ color: '#fca5a5', fontWeight: 600, marginBottom: '4px' }}>
                  Submission failed
                </p>
                <p style={{ color: '#fecaca', fontSize: '0.875rem' }}>
                  {submitStatus.message}
                </p>
              </div>
            </div>
          )}

          {/* Contact Form */}
          <div style={{
            background: 'rgba(30, 41, 59, 0.5)',
            backdropFilter: 'blur(20px)',
            border: '1px solid rgba(148, 163, 184, 0.1)',
            borderRadius: '16px',
            padding: '40px',
            boxShadow: '0 20px 60px rgba(0, 0, 0, 0.3)',
          }}>
            {/* The page is prerendered: used before the app runs, the form would submit itself into the address */}
            <form inert={!ready} onSubmit={handleSubmit} style={{ display: 'flex', flexDirection: 'column', gap: '24px' }}>
              {/* Type Selection */}
              <div>
                <label htmlFor="type" style={{ display: 'block', fontSize: '0.875rem', fontWeight: 600, color: '#e2e8f0', marginBottom: '8px' }}>
                  What can we help you with?
                </label>
                <Select value={formData.type} onValueChange={(value) => handleFieldChange('type', value)}>
                  <SelectTrigger style={{ background: 'rgba(15, 23, 42, 0.6)', borderColor: 'rgba(148, 163, 184, 0.2)', color: '#e2e8f0' }}>
                    {/* Named here so the prerendered page shows it. Its HTML can't know about ?type= */}
                    <SelectValue placeholder="Select a request type">
                      {CONTACT_TYPES[ready ? formData.type : 'support']}
                    </SelectValue>
                  </SelectTrigger>
                  <SelectContent>
                    {Object.entries(CONTACT_TYPES).map(([value, label]) => (
                      <SelectItem key={value} value={value}>{label}</SelectItem>
                    ))}
                  </SelectContent>
                </Select>
              </div>

              {/* Email */}
              <div>
                <label htmlFor="email" style={{ display: 'block', fontSize: '0.875rem', fontWeight: 600, color: '#e2e8f0', marginBottom: '8px' }}>
                  Your Email
                </label>
                <Input
                  type="email"
                  id="email"
                  name="email"
                  value={formData.email}
                  onChange={handleChange}
                  required
                  placeholder="you@example.com"
                  style={{ background: 'rgba(15, 23, 42, 0.6)', borderColor: 'rgba(148, 163, 184, 0.2)', color: '#e2e8f0' }}
                />
              </div>

              {/* Subject */}
              <div>
                <label htmlFor="subject" style={{ display: 'block', fontSize: '0.875rem', fontWeight: 600, color: '#e2e8f0', marginBottom: '8px' }}>
                  Subject
                </label>
                <Input
                  type="text"
                  id="subject"
                  name="subject"
                  value={formData.subject}
                  onChange={handleChange}
                  required
                  minLength={5}
                  maxLength={200}
                  placeholder="Brief summary of your message"
                  style={{ background: 'rgba(15, 23, 42, 0.6)', borderColor: 'rgba(148, 163, 184, 0.2)', color: '#e2e8f0' }}
                />
                <p style={{ marginTop: '4px', fontSize: '0.75rem', color: '#64748b' }}>
                  {formData.subject.length}/200 characters
                </p>
              </div>

              {/* Description */}
              <div>
                <label htmlFor="description" style={{ display: 'block', fontSize: '0.875rem', fontWeight: 600, color: '#e2e8f0', marginBottom: '8px' }}>
                  Description
                </label>
                <Textarea
                  id="description"
                  name="description"
                  value={formData.description}
                  onChange={handleChange}
                  required
                  minLength={20}
                  maxLength={5000}
                  rows={8}
                  placeholder="Please provide as much detail as possible..."
                  style={{
                    background: 'rgba(15, 23, 42, 0.6)',
                    borderColor: 'rgba(148, 163, 184, 0.2)',
                    color: '#e2e8f0',
                    resize: 'vertical',
                  }}
                />
                <p style={{ marginTop: '4px', fontSize: '0.75rem', color: '#64748b' }}>
                  {formData.description.length}/5000 characters (min 20)
                </p>
              </div>

              {/* Submit Button */}
              <Button
                type="submit"
                disabled={isSubmitting}
                style={{
                  width: '100%',
                  display: 'flex',
                  alignItems: 'center',
                  justifyContent: 'center',
                  padding: '14px 24px',
                  background: 'linear-gradient(135deg, var(--gradient-start) 0%, var(--gradient-mid) 100%)',
                  color: 'white',
                  fontSize: '1rem',
                  fontWeight: 600,
                  borderRadius: '10px',
                  border: 'none',
                  cursor: isSubmitting ? 'not-allowed' : 'pointer',
                  opacity: isSubmitting ? 0.6 : 1,
                  transition: 'all 0.3s ease',
                  boxShadow: '0 4px 15px rgba(var(--gradient-start-rgb), 0.3)',
                }}
                onMouseEnter={(e) => {
                  if (!isSubmitting) {
                    e.currentTarget.style.transform = 'translateY(-2px)';
                    e.currentTarget.style.boxShadow = '0 6px 20px rgba(var(--gradient-start-rgb), 0.4)';
                  }
                }}
                onMouseLeave={(e) => {
                  e.currentTarget.style.transform = 'translateY(0)';
                  e.currentTarget.style.boxShadow = '0 4px 15px rgba(var(--gradient-start-rgb), 0.3)';
                }}
              >
                {isSubmitting ? (
                  <>
                    <svg
                      className="animate-spin"
                      style={{ marginRight: '12px', width: '20px', height: '20px' }}
                      xmlns="http://www.w3.org/2000/svg"
                      fill="none"
                      viewBox="0 0 24 24"
                    >
                      <circle
                        style={{ opacity: 0.25 }}
                        cx="12"
                        cy="12"
                        r="10"
                        stroke="currentColor"
                        strokeWidth="4"
                      />
                      <path
                        style={{ opacity: 0.75 }}
                        fill="currentColor"
                        d="M4 12a8 8 0 018-8V0C5.373 0 0 5.373 0 12h4zm2 5.291A7.962 7.962 0 014 12H0c0 3.042 1.135 5.824 3 7.938l3-2.647z"
                      />
                    </svg>
                    Submitting...
                  </>
                ) : (
                  <>
                    <Send style={{ width: '20px', height: '20px', marginRight: '8px' }} />
                    Submit
                  </>
                )}
              </Button>
            </form>

            {/* Rate Limit Notice */}
            <div style={{
              marginTop: '24px',
              padding: '14px 16px',
              background: 'rgba(59, 130, 246, 0.1)',
              border: '1px solid rgba(59, 130, 246, 0.2)',
              borderRadius: '10px',
            }}>
              <p style={{ fontSize: '0.8125rem', color: '#93c5fd' }}>
                <strong>Note:</strong> To prevent spam, submissions are limited to one every 5 minutes per device.
              </p>
            </div>
          </div>
        </div>
      </div>
      <Footer />
    </>
  );
}
