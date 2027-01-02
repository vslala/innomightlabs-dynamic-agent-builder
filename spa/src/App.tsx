import { lazy, Suspense, useEffect, useRef, type ComponentType, type ReactElement } from 'react';
import { BrowserRouter, Navigate, Route, Routes, useLocation } from 'react-router-dom';
import { ProtectedRoute } from './components/auth/ProtectedRoute';
import { AppLinkRouter } from './components/platform/AppLinkRouter';
import { platform } from './platform';
import { DashboardLayout } from './components/dashboard/DashboardLayout';
import { RateLimitBanner } from './components/RateLimitBanner';
import { SiteConcierge } from './components/SiteConcierge';
import { LoadingState } from './components/ui';
import { PUBLIC_PAGES, type PublicPath } from './routes/publicPages';
import { PUBLIC_PAGE_MODULES } from './routes/publicPageModules';
import { useDocumentHead } from './hooks/useDocumentHead';
import { captureInvitationToken } from './pages/invitations/continuation';

const basename = import.meta.env.BASE_URL;

const LandingPage = lazyRoute(PUBLIC_PAGE_MODULES['/'].load, 'LandingPage');
const IlaPage = lazyRoute(PUBLIC_PAGE_MODULES['/features/ila'].load, 'IlaPage');
const AgentsPage = lazyRoute(PUBLIC_PAGE_MODULES['/features/agents'].load, 'AgentsPage');
const LeadsPage = lazyRoute(PUBLIC_PAGE_MODULES['/features/leads'].load, 'LeadsPage');
const AutomationsPage = lazyRoute(PUBLIC_PAGE_MODULES['/features/automations'].load, 'AutomationsPage');
const Login = lazyRoute(() => import('./pages/Login'), 'Login');
const AcceptInvitationPage = lazyRoute(() => import('./pages/invitations/AcceptInvitationPage'), 'AcceptInvitationPage');
const LoginSuccess = lazyRoute(() => import('./pages/LoginSuccess'), 'LoginSuccess');
const Pricing = lazyRoute(PUBLIC_PAGE_MODULES['/pricing'].load, 'Pricing');
const PaymentSuccess = lazyRoute(() => import('./pages/PaymentSuccess'), 'PaymentSuccess');
const PaymentCancel = lazyRoute(() => import('./pages/PaymentCancel'), 'PaymentCancel');
const QuickStart = lazyRoute(PUBLIC_PAGE_MODULES['/docs/quick-start'].load, 'QuickStart');
const AgentToAgent = lazyRoute(PUBLIC_PAGE_MODULES['/docs/agent-to-agent'].load, 'AgentToAgent');
const PublicApi = lazyRoute(PUBLIC_PAGE_MODULES['/docs/public-api'].load, 'PublicApi');
const Automations = lazyRoute(PUBLIC_PAGE_MODULES['/docs/automations'].load, 'Automations');
const WhatsNew = lazyRoute(PUBLIC_PAGE_MODULES['/whats-new'].load, 'WhatsNew');
const SitemapPage = lazyRoute(PUBLIC_PAGE_MODULES['/sitemap'].load, 'SitemapPage');
const FAQ = lazyRoute(PUBLIC_PAGE_MODULES['/docs/faq'].load, 'FAQ');
const Terms = lazyRoute(PUBLIC_PAGE_MODULES['/legal/terms'].load, 'Terms');
const PricingPolicy = lazyRoute(PUBLIC_PAGE_MODULES['/legal/pricing'].load, 'PricingPolicy');
const Privacy = lazyRoute(PUBLIC_PAGE_MODULES['/legal/privacy'].load, 'Privacy');
const BookDemo = lazyRoute(PUBLIC_PAGE_MODULES['/book-demo'].load, 'BookDemo');
const Contact = lazyRoute(PUBLIC_PAGE_MODULES['/contact'].load, 'Contact');
const DownloadsPage = lazyRoute(PUBLIC_PAGE_MODULES['/downloads'].load, 'DownloadsPage');
const PluginDetailsPage = lazyRoute(PUBLIC_PAGE_MODULES['/downloads/plugins/wordpress-ai-search'].load, 'PluginDetailsPage');
const Overview = lazyRoute(() => import('./pages/dashboard/Overview'), 'Overview');
const AgentsList = lazyRoute(() => import('./pages/dashboard/AgentsList'), 'AgentsList');
const AgentCreate = lazyRoute(() => import('./pages/dashboard/AgentCreate'), 'AgentCreate');
const BuildPage = lazyRoute(() => import('./pages/dashboard/build/BuildPage'), 'BuildPage');
const KitDetailPage = lazyRoute(() => import('./pages/dashboard/build/KitDetailPage'), 'KitDetailPage');
const OAuthPopupDone = lazyRoute(() => import('./pages/dashboard/oauth/OAuthPopupDone'), 'OAuthPopupDone');
const BlueprintsPage = lazyRoute(() => import('./pages/dashboard/blueprints/BlueprintsPage'), 'BlueprintsPage');
const AgentMarketplacePage = lazyRoute(() => import('./pages/dashboard/agent-marketplace/AgentMarketplacePage'), 'AgentMarketplacePage');
const MarketplaceAgentDetail = lazyRoute(() => import('./pages/dashboard/agent-marketplace/MarketplaceAgentDetail'), 'MarketplaceAgentDetail');
const Conversations = lazyRoute(() => import('./pages/dashboard/Conversations'), 'Conversations');
const ConversationDetail = lazyRoute(() => import('./pages/dashboard/ConversationDetail'), 'ConversationDetail');
const ArtifactsPage = lazyRoute(() => import('./pages/dashboard/ArtifactsPage'), 'ArtifactsPage');
const ArtifactOpenPage = lazyRoute(() => import('./pages/dashboard/ArtifactOpenPage'), 'ArtifactOpenPage');
const KnowledgeBases = lazyRoute(() => import('./pages/dashboard/KnowledgeBases'), 'KnowledgeBases');
const KnowledgeBaseDetail = lazyRoute(() => import('./pages/dashboard/KnowledgeBaseDetail'), 'KnowledgeBaseDetail');
const Settings = lazyRoute(() => import('./pages/dashboard/Settings'), 'Settings');
const ConnectorsPage = lazyRoute(() => import('./pages/dashboard/ConnectorsPage'), 'ConnectorsPage');
const AgentDetailLayout = lazyRoute(() => import('./pages/dashboard/agent-detail/AgentDetailLayout'), 'AgentDetailLayout');
const AgentOverviewPage = lazyRoute(() => import('./pages/dashboard/agent-detail/AgentOverviewPage'), 'AgentOverviewPage');
const AgentMemoryPage = lazyRoute(() => import('./pages/dashboard/agent-detail/AgentMemoryPage'), 'AgentMemoryPage');
const AgentDreamPage = lazyRoute(() => import('./pages/dashboard/agent-detail/AgentDreamPage'), 'AgentDreamPage');
const AgentApiKeysPage = lazyRoute(() => import('./pages/dashboard/agent-detail/AgentApiKeysPage'), 'AgentApiKeysPage');
const AgentKnowledgeBasesPage = lazyRoute(() => import('./pages/dashboard/agent-detail/AgentKnowledgeBasesPage'), 'AgentKnowledgeBasesPage');
const AgentSkillsPage = lazyRoute(() => import('./pages/dashboard/agent-detail/AgentSkillsPage'), 'AgentSkillsPage');
const AgentMCPToolsPage = lazyRoute(() => import('./pages/dashboard/agent-detail/AgentMCPToolsPage'), 'AgentMCPToolsPage');
const AgentA2ATasksPage = lazyRoute(() => import('./pages/dashboard/agent-detail/AgentA2ATasksPage'), 'AgentA2ATasksPage');
const AgentAnalyticsPage = lazyRoute(() => import('./pages/dashboard/agent-detail/AgentAnalyticsPage'), 'AgentAnalyticsPage');
const LeadsLayout = lazyRoute(() => import('./pages/dashboard/leads/LeadsLayout'), 'LeadsLayout');
const CapturesPage = lazyRoute(() => import('./pages/dashboard/leads/CapturesPage'), 'CapturesPage');
const LeadFormsPage = lazyRoute(() => import('./pages/dashboard/leads/FormsPage'), 'FormsPage');
const LeadFormEditorPage = lazyRoute(() => import('./pages/dashboard/leads/FormEditorPage'), 'FormEditorPage');
const LeadSettingsPage = lazyRoute(() => import('./pages/dashboard/leads/LeadSettingsPage'), 'LeadSettingsPage');
const AutomationsListPage = lazyRoute(() => import('./pages/dashboard/automations/AutomationsListPage'), 'AutomationsListPage');
const AutomationDetailLayout = lazyRoute(() => import('./pages/dashboard/automations/AutomationDetailLayout'), 'AutomationDetailLayout');
const AutomationWorkspacePage = lazyRoute(() => import('./pages/dashboard/automations/AutomationWorkspacePage'), 'AutomationWorkspacePage');
const WorkspaceRedirect = lazyRoute(() => import('./pages/dashboard/automations/WorkspaceRedirect'), 'WorkspaceRedirect');
const RunInspectorPage = lazyRoute(() => import('./pages/dashboard/automations/run-inspector/RunInspectorPage'), 'RunInspectorPage');
const AutomationMarketplacePage = lazyRoute(() => import('./pages/dashboard/automation-marketplace/AutomationMarketplacePage'), 'AutomationMarketplacePage');
const AutomationMarketplaceDetail = lazyRoute(() => import('./pages/dashboard/automation-marketplace/AutomationMarketplaceDetail'), 'AutomationMarketplaceDetail');
const WhatsNewPage = lazyRoute(() => import('./pages/dashboard/WhatsNewPage'), 'WhatsNewPage');
const IamLayout = lazyRoute(() => import('./pages/dashboard/iam/IamLayout'), 'IamLayout');
const MembersPage = lazyRoute(() => import('./pages/dashboard/iam/MembersPage'), 'MembersPage');
const MemberPermissionsPage = lazyRoute(() => import('./pages/dashboard/iam/MemberPermissionsPage'), 'MemberPermissionsPage');

function lazyRoute<T extends Record<string, ComponentType>>(
  loader: () => Promise<T>,
  exportName: keyof T
) {
  return lazy(async () => {
    const module = await loader();
    return { default: module[exportName] };
  });
}

function ScrollToHash() {
  const location = useLocation();
  const openedAt = useRef(location);

  useEffect(() => {
    if (!location.hash) {
      // The browser places the address the app opened on: a reload of a prerendered page keeps its scroll position.
      if (location !== openedAt.current) window.scrollTo({ top: 0, behavior: 'smooth' });
      return;
    }
    const id = location.hash.replace('#', '');
    const target = document.getElementById(id);
    if (!target) {
      return;
    }
    target.scrollIntoView({ behavior: 'smooth', block: 'start' });
  }, [location]);

  return null;
}

/** Keyed by every public path, so a page cannot be listed without a component or routed without being listed. */
const publicPageElements: Record<PublicPath, ReactElement> = {
  '/': <Home />,
  '/features/ila': <IlaPage />,
  '/features/agents': <AgentsPage />,
  '/features/leads': <LeadsPage />,
  '/features/automations': <AutomationsPage />,
  '/pricing': <Pricing />,
  '/book-demo': <BookDemo />,
  '/contact': <Contact />,
  '/downloads': <DownloadsPage />,
  '/downloads/plugins/wordpress-ai-search': <PluginDetailsPage />,
  '/downloads/plugins/:pluginId': <PluginDetailsPage />,
  '/docs/quick-start': <QuickStart />,
  '/docs/automations': <Automations />,
  '/docs/agent-to-agent': <AgentToAgent />,
  '/docs/public-api': <PublicApi />,
  '/docs/faq': <FAQ />,
  '/whats-new': <WhatsNew />,
  '/legal/terms': <Terms />,
  '/legal/privacy': <Privacy />,
  '/legal/pricing': <PricingPolicy />,
  '/sitemap': <SitemapPage />,
  '/login': <Login />,
  '/login-success': <LoginSuccess />,
  '/invitations/accept': <AcceptInvitationPage />,
  '/payments/success': <PaymentSuccess />,
  '/payments/cancel': <PaymentCancel />,
};

/** The website's home is the landing page; the store apps open straight into the product. */
function Home() {
  return platform().publicSite ? <LandingPage /> : <Navigate to="/dashboard" replace />;
}

function PublicSiteConcierge() {
  const location = useLocation();
  return location.pathname.replace(/\/$/, '') === '/invitations/accept' ? null : <SiteConcierge />;
}

/**
 * Everything inside the router. The browser wraps it in a BrowserRouter and the prerender step
 * (entry-prerender.tsx) in a StaticRouter, so both draw the same tree.
 */
export function AppContent() {
  useDocumentHead();

  return (
    <>
      <ScrollToHash />
      {platform().publicSite && <PublicSiteConcierge />}
      <AppLinkRouter />
      <RateLimitBanner />
      <Suspense fallback={<LoadingState />}>
        <Routes>
          {/* Public routes, listed in routes/publicPages.ts */}
          {PUBLIC_PAGES.map((page) => (
            <Route key={page.path} path={page.path} element={publicPageElements[page.path]} />
          ))}

        {/* Protected dashboard routes */}
        <Route
          path="/dashboard"
          element={
            <ProtectedRoute>
              <DashboardLayout />
            </ProtectedRoute>
          }
        >
          <Route index element={<Overview />} />
          <Route path="agents" element={<AgentsList />} />
          <Route path="agents/new" element={<AgentCreate />} />
          <Route path="agents/marketplace" element={<AgentMarketplacePage />} />
          <Route path="agents/marketplace/:templateId" element={<MarketplaceAgentDetail />} />
          <Route path="agents/:agentId" element={<AgentDetailLayout />}>
            <Route index element={<AgentOverviewPage />} />
            <Route path="memory" element={<AgentMemoryPage />} />
            <Route path="dream" element={<AgentDreamPage />} />
            <Route path="api-keys" element={<AgentApiKeysPage />} />
            <Route path="knowledge-bases" element={<AgentKnowledgeBasesPage />} />
            <Route path="skills" element={<AgentSkillsPage />} />
            <Route path="mcp-tools" element={<AgentMCPToolsPage />} />
            <Route path="a2a-tasks" element={<AgentA2ATasksPage />} />
            <Route path="analytics" element={<AgentAnalyticsPage />} />
          </Route>
          <Route path="automations" element={<AutomationsListPage />} />
          <Route path="automations/marketplace" element={<AutomationMarketplacePage />} />
          <Route path="automations/marketplace/:templateId" element={<AutomationMarketplaceDetail />} />
          <Route path="automations/:automationId" element={<AutomationDetailLayout />}>
            <Route index element={<AutomationWorkspacePage />} />
            {/* Triggers, runs, and analytics are panels in the workspace now. */}
            <Route path="triggers" element={<WorkspaceRedirect step="trigger" />} />
            <Route path="runs" element={<WorkspaceRedirect panel="runs" />} />
            <Route path="runs/:runId" element={<RunInspectorPage />} />
            <Route path="analytics" element={<WorkspaceRedirect panel="analytics" />} />
          </Route>
          <Route path="leads" element={<LeadsLayout />}>
            <Route index element={<CapturesPage />} />
            <Route path="forms" element={<LeadFormsPage />} />
            <Route path="forms/new" element={<LeadFormEditorPage />} />
            <Route path="forms/:formId" element={<LeadFormEditorPage />} />
            <Route path="settings" element={<LeadSettingsPage />} />
          </Route>
          <Route path="conversations" element={<Conversations />} />
          <Route path="conversations/:conversationId" element={<ConversationDetail />} />
          <Route path="artifacts" element={<ArtifactsPage />} />
          <Route path="artifacts/:artifactId" element={<ArtifactOpenPage />} />
          <Route path="build" element={<BuildPage />} />
          <Route path="build/kits/:kitId" element={<KitDetailPage />} />
          <Route path="oauth/done" element={<OAuthPopupDone />} />
          <Route path="blueprints" element={<BlueprintsPage />} />
          <Route path="knowledge-bases" element={<KnowledgeBases />} />
          <Route path="knowledge-bases/:kbId" element={<KnowledgeBaseDetail />} />
          <Route path="connectors" element={<ConnectorsPage />} />
          <Route path="iam" element={<IamLayout />}>
            <Route index element={<Navigate to="members" replace />} />
            <Route path="members" element={<MembersPage />} />
            <Route path="members/:userId" element={<MemberPermissionsPage />} />
          </Route>
          <Route path="whats-new" element={<WhatsNewPage />} />
          <Route path="settings" element={<Settings />} />
          </Route>
        </Routes>
      </Suspense>
    </>
  );
}

function App() {
  // Strip link secrets before lazy routes or external site widgets can render.
  if (window.location.pathname.replace(/\/$/, '').endsWith('/invitations/accept')) {
    captureInvitationToken(window.location, window.history, () => window.sessionStorage);
  }
  return (
    <BrowserRouter basename={basename}>
      <AppContent />
    </BrowserRouter>
  );
}

export default App;
