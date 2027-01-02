import { Link } from 'react-router-dom';
import { FEATURES } from '../routes/features';
import styles from './Footer.module.css';
import { platform } from '../platform';
import { useBrowserValue } from '../hooks/useBrowserValue';

/** Set by vite.config.ts: the year the prerendered pages were built. */
declare const __BUILD_YEAR__: number;

export function Footer() {
  const year = useBrowserValue(() => new Date().getFullYear(), __BUILD_YEAR__);

  return <footer className={styles.footer}>
    <nav className={styles.container} aria-label="Footer navigation">
      <Link to="/">Home</Link>
      {FEATURES.map(feature => <Link key={feature.path} to={feature.path}>{feature.title}</Link>)}
      {platform().commerce.canSellSubscriptions && <Link to="/pricing">Pricing</Link>}
      <Link to="/book-demo">Book a free session</Link>
      <Link to="/contact">Contact</Link>
      <Link to="/docs/quick-start">Docs</Link>
      <Link to="/whats-new">What's New</Link>
      <Link to="/legal/privacy">Privacy Policy</Link>
      <Link to="/legal/pricing">Pricing Policy</Link>
      <Link to="/legal/terms">Terms of Service</Link>
      <Link to="/sitemap">Sitemap</Link>
      <span>© {year} InnomightLabs</span>
    </nav>
  </footer>;
}
