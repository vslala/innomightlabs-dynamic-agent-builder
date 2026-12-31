import { Footer } from '../../components/Footer';
import { Navbar } from '../../components/Navbar';
import styles from './Legal.module.css';

const sections = [
  { id: 'information-we-collect', label: 'Information we collect' },
  { id: 'connected-services', label: 'Connected services' },
  { id: 'how-we-use-information', label: 'How we use information' },
  { id: 'ai-processing', label: 'AI and automated processing' },
  { id: 'how-we-share-information', label: 'How we share information' },
  { id: 'storage-and-security', label: 'Storage and security' },
  { id: 'retention', label: 'How long we keep information' },
  { id: 'your-controls', label: 'Your choices and controls' },
  { id: 'international-processing', label: 'International processing' },
  { id: 'children', label: 'Children' },
  { id: 'changes', label: 'Changes to this policy' },
  { id: 'contact', label: 'Contact us' },
];

export function Privacy() {
  return (
    <>
      <Navbar />
      <main className={styles.page}>
        <div className={styles.container}>
          <header className={styles.header}>
            <span className={styles.eyebrow}>Legal</span>
            <h1 className={styles.title}>Privacy Policy</h1>
            <p className={styles.subtitle}>
              This policy explains how InnoMight Labs collects, uses, shares, stores, and protects
              information when you use our AI-agent platform, websites, tools, workflows, and
              optional integrations.
            </p>
            <time className={styles.updated} dateTime="2026-12-31">
              Effective December 31, 2026
            </time>
          </header>

          <div className={styles.documentLayout}>
            <nav className={styles.sideNav} aria-label="Privacy policy sections">
              <span className={styles.navTitle}>On this page</span>
              <ul className={styles.navList}>
                {sections.map((section) => (
                  <li key={section.id}>
                    <a className={styles.navLink} href={`#${section.id}`}>
                      {section.label}
                    </a>
                  </li>
                ))}
              </ul>
            </nav>

            <article className={styles.content}>
              <section className={styles.overview} aria-labelledby="privacy-overview">
                <h2 id="privacy-overview">Privacy policy overview</h2>
                <p>
                  InnoMight Labs is operated by INNOMIGHT LABS LTD, a private company limited by
                  shares registered in England and Wales (company number 17491874), which is the
                  data controller for the information described in this policy. InnoMight Labs
                  provides a platform for creating and operating customizable AI
                  agents and workflows. The information we process depends on the features you use,
                  the content you provide, and the tools or services you choose to connect.
                </p>
                <ul>
                  <li>You control which optional integrations are connected to your account.</li>
                  <li>Connected data is used to provide actions and results you request or configure.</li>
                  <li>
                    We do not sell personal information, Google Workspace data, or data we receive
                    from social networks.
                  </li>
                  <li>
                    Google Workspace data is not used for advertising, surveillance, credit
                    decisions, or generalized AI-model training.
                  </li>
                </ul>
              </section>

              <section className={styles.section} id="information-we-collect">
                <h2>Information we collect</h2>
                <p>
                  We collect information directly from you, automatically when you use the service,
                  and from services you deliberately connect to InnoMight Labs.
                </p>

                <h3>Account and profile information</h3>
                <p>
                  When you register or manage an account, we may collect your name, email address,
                  profile image, authentication identifiers, preferences, and organization or
                  workspace information.
                </p>

                <h3>Content and configuration you provide</h3>
                <p>
                  We process prompts, conversations, uploaded files, agent instructions, memory,
                  knowledge sources, tool settings, automation settings, feedback, and generated
                  outputs that you provide or create through the service.
                </p>

                <h3>Usage, device, and diagnostic information</h3>
                <p>
                  We may collect feature interactions, tool and workflow execution records, browser
                  and device information, IP address, timestamps, error information, security
                  events, and performance data. We use this information to operate, secure, support,
                  and understand the service.
                </p>

                <h3>Billing information</h3>
                <p>
                  If you purchase a paid service, our payment provider processes payment details.
                  We may receive subscription, billing-status, and transaction information, but we
                  do not store complete payment-card details.
                </p>
              </section>

              <section className={styles.section} id="connected-services">
                <h2>Information from connected services</h2>
                <p>
                  You may optionally connect third-party services to an agent or workflow. The
                  information we receive depends on the service, the permissions you approve, and
                  the actions you request or configure. Connecting one service is not required to
                  use unrelated InnoMight Labs features.
                </p>
                <p>
                  We use authorization credentials to maintain the connection and request data from
                  the provider. You can disconnect a service at any time. Third-party services are
                  also governed by their own terms and privacy policies.
                </p>

                <h3 id="connected-accounts">Connected accounts</h3>
                <p>
                  You can connect Google Drive, Gmail, email mailboxes and social accounts so that
                  your agents and automations can work with them. Each is optional, and we ask for
                  its permissions in context, only when you connect the skill or account that needs
                  them. For Google and social accounts you sign in with the provider and approve the
                  permissions it shows, and we never see or store your password for that service. An
                  email mailbox is different: you give us an app password, described below. We do
                  not access a connected account's data before you authorize the connection.
                </p>

                <p id="google-workspace-data">
                  <strong>Google Drive.</strong> The Google Drive integration uses the{' '}
                  <code>https://www.googleapis.com/auth/drive.file</code> scope. It only allows
                  access to files InnoMight Labs creates for you and files you choose with
                  Google&rsquo;s file picker. It does not allow searching or reading the rest of
                  your Drive, and choosing a folder does not include the files inside it. An
                  authorized agent or workflow can search, read or export supported content,
                  update, and move to trash those files when you request or configure that action.
                </p>
                <p>
                  <strong>Gmail sign-in.</strong> Signing in with Google for Gmail uses the{' '}
                  <code>https://www.googleapis.com/auth/gmail.labels</code> scope. It allows an
                  authorized agent or workflow to list, create, rename and delete your Gmail
                  labels, and to see how many messages each one holds. It cannot read, send,
                  change or delete any message.
                </p>
                <p>
                  <strong>Gmail with your own Google client.</strong> You can instead connect Gmail
                  through an OAuth client you create in your own Google Cloud project, which asks
                  for the{' '}
                  <code>https://www.googleapis.com/auth/gmail.modify</code> scope. An authorized
                  agent or workflow can then search and read messages, mark them read or unread,
                  archive them, move them to trash, save drafts and send email when you request or
                  configure those actions. It asks for your approval before sending, and it does
                  not permanently delete messages. We store your client ID and client secret
                  encrypted with the connection until you disconnect it.
                </p>
                <p>
                  <strong>Email mailboxes.</strong> You can also connect a mailbox, including a
                  Gmail mailbox, over IMAP and SMTP with an app password you create with your
                  provider. We store that password encrypted until you disconnect the mailbox. An
                  authorized agent or workflow can search and read messages, mark them read or
                  unread, archive them, move them to trash, save drafts and send email when you
                  request or configure those actions. It asks for your approval before sending,
                  and it does not permanently delete messages. You can revoke the app password with
                  your provider at any time.
                </p>

                <p id="social-accounts">
                  <strong>Social accounts.</strong> You can connect social accounts, such as a
                  LinkedIn profile, a LinkedIn Page you administer, a Facebook Page you manage, an
                  Instagram professional account linked to one of your Pages, or a Threads profile, so
                  that your agents and automations can publish posts to them. An account admin connects each one. When you
                  connect a social account, we receive and store:
                </p>
                <ul>
                  <li>
                    the access token the network issues (encrypted), the permissions you granted,
                    and when the token expires;
                  </li>
                  <li>
                    the network's identifier for the profile or Page, its name or handle, and its
                    profile picture address;
                  </li>
                  <li>
                    for Facebook, Instagram and Threads, the identifier Meta gives InnoMight Labs for
                    the person who granted access, so that we can act when they remove the app or ask
                    for their data to be deleted; and
                  </li>
                  <li>
                    for a Page, the list of Pages you can post to and the Instagram accounts linked
                    to them, so that each one can be connected as a separate account.
                  </li>
                </ul>
                <p>
                  We use this information only to show which accounts are connected, to publish the
                  posts you or your agents prepare and, where the network allows it (Facebook Pages, Instagram and Threads),
                  to read back the account's own recent posts when an agent asks, so it does not
                  repeat a post. We do not store the posts it reads. An agent can publish only after you have
                  approved it: either the exact post, shown to you before it is sent, or a step in an
                  automation that you approved in advance. When a post is published, its text and
                  images, or the document attached to it, are sent to the network. Instagram and Threads fetch a post's images from a
                  web address instead of receiving them, so we keep a copy of each image, fitted to
                  the network, at an unguessable address that stops working after an hour, and
                  delete the copy within two days. We keep a record of each post's destination,
                  status and link for 180 days, so you can see what was published and so that a post
                  is never sent twice. We use data from social networks only for these features. We
                  do not use it for advertising or profiling, or to train generalized AI models.
                </p>
              </section>

              <section className={styles.section} id="how-we-use-information">
                <h2>How we use information</h2>
                <p>We use information to:</p>
                <ul>
                  <li>provide, maintain, and secure InnoMight Labs;</li>
                  <li>authenticate users and connected services;</li>
                  <li>run agents, memory, knowledge retrieval, tools, and workflows;</li>
                  <li>return requested answers, summaries, actions, and other outputs;</li>
                  <li>process subscriptions and provide customer support;</li>
                  <li>diagnose failures, prevent abuse, and improve service reliability;</li>
                  <li>communicate about the service and material policy changes; and</li>
                  <li>comply with law and enforce our agreements.</li>
                </ul>

                <h3 id="google-data-use">Additional limits for Google Workspace data</h3>
                <p>
                  We use Google Workspace data only to provide user-facing features that you
                  request or configure, maintain the authorized connection, protect the service,
                  diagnose failures, and comply with applicable law. An agent is not permitted to
                  browse or act on your Google Workspace data for an unrelated purpose.
                </p>
                <p>
                  We do not use raw, aggregated, anonymized, or derived Google Workspace data to
                  develop, train, or improve generalized or non-personalized AI or machine-learning
                  models. We do not use it for advertising, retargeting, profiling, surveillance,
                  creditworthiness, lending, or another purpose unrelated to the user-facing
                  feature you requested.
                </p>
              </section>

              <section className={styles.section} id="ai-processing">
                <h2>AI and automated processing</h2>
                <p>
                  InnoMight Labs uses AI models to interpret instructions, select configured tools,
                  and generate responses or workflow results. Relevant prompts, connected content,
                  and tool results may be sent to the AI model provider selected for the agent only
                  as needed to complete the requested feature.
                </p>
                <p>
                  We require providers acting on our behalf to process Google Workspace data only
                  to provide the requested feature and not for their own advertising or to train a
                  generalized AI model. AI outputs may be incomplete or inaccurate, and users
                  should review important outputs and actions.
                </p>
              </section>

              <section className={styles.section} id="how-we-share-information">
                <h2>How we share information</h2>
                <p>
                  We do not sell personal information. We may share the minimum information needed
                  with hosting, infrastructure, AI-model, authentication, payment, analytics,
                  communications, and support providers that help us operate the service. These
                  providers may process information only for the services they provide to us and
                  under appropriate confidentiality and security obligations.
                </p>
                <p>
                  We may also disclose information with your consent, to protect the service and its
                  users, when required by applicable law, or in connection with a merger,
                  acquisition, financing, reorganization, or sale of assets subject to applicable
                  notice and consent requirements.
                </p>

                <h3 id="google-data-sharing">Additional limits for Google Workspace data</h3>
                <p>
                  Google Workspace data is transferred only when necessary to provide the
                  user-facing feature you requested and with your consent, for security purposes,
                  to comply with applicable law, or as part of a business transaction after
                  obtaining any explicit prior consent required by Google policy or applicable law.
                </p>
                <p>
                  Our use and transfer of information received from Google APIs adheres to the{' '}
                  <a
                    className={styles.link}
                    href="https://developers.google.com/terms/api-services-user-data-policy"
                    target="_blank"
                    rel="noreferrer"
                  >
                    Google API Services User Data Policy
                  </a>
                  , including the Limited Use requirements.
                </p>

                <h3>Human access</h3>
                <p>
                  Our personnel do not read Google files or messages unless you give affirmative
                  permission for us to view specific data for support, access is necessary to
                  investigate a security or abuse incident, access is required by law, or the data
                  has been aggregated and is used for lawful internal operations without
                  identifying you.
                </p>

                <h3 id="public-authority-requests">Requests from public authorities</h3>
                <p>
                  This section covers requests from a government, court, regulator or
                  law-enforcement agency for personal data about our users. That includes data we
                  receive from services our users connect, such as Google, LinkedIn and Meta.
                </p>
                <ul>
                  <li>
                    <strong>How to make a request.</strong> Send it in writing to{' '}
                    <a className={styles.link} href="mailto:hello@innomightlabs.com">
                      hello@innomightlabs.com
                    </a>
                    , or serve it on INNOMIGHT LABS LTD at its registered office, 47 Hallgarth,
                    Consett, England, DH8 8BL. We disclose user data only under valid legal process
                    (a court order, warrant, or a notice issued under the law that binds us), never
                    in response to an informal request.
                  </li>
                  <li>
                    <strong>We review every request for legality.</strong> Before we respond, we
                    verify that the request is genuine. We check that the requester has the authority
                    and jurisdiction to make it, the legal basis it relies on, that it names specific
                    users, dates and data, and that it is necessary and proportionate. We also check
                    that complying wouldn't break another law that protects our users, such as UK
                    data protection law. We take legal advice when we need it.
                  </li>
                  <li>
                    <strong>We challenge unlawful requests.</strong> If a request has no valid legal
                    basis, or is overbroad, disproportionate or improperly served, we ask for it to
                    be withdrawn or narrowed. If needed, we challenge it through the available legal
                    remedies, and we disclose nothing while the challenge is pending where the law
                    allows it. We also challenge non-disclosure orders that aren't justified.
                  </li>
                  <li>
                    <strong>We disclose the minimum.</strong> We read requests narrowly and disclose
                    only the data the request lawfully requires, for the users and dates it covers.
                    We never disclose passwords or access tokens, including tokens issued by the
                    services our users connect, and we don't create data to answer a request.
                  </li>
                  <li>
                    <strong>We tell the user.</strong> Unless the law forbids it, we notify the
                    affected user and send them a copy of the request before we disclose anything,
                    so they can object. If the law forbids notice, we notify them as soon as the
                    restriction ends. In a genuine emergency involving a risk of death or serious
                    harm we may disclose limited data without legal process, then notify the user
                    afterwards unless that would increase the risk.
                  </li>
                  <li>
                    <strong>We document every request.</strong> We record each request, our legal
                    assessment, the people who made the decision, any challenge, and what we
                    disclosed or why we disclosed nothing. We keep these records for six years.
                  </li>
                </ul>
              </section>

              <section className={styles.section} id="storage-and-security">
                <h2>How we store and secure information</h2>
                <p>
                  We use administrative, technical, and organizational safeguards designed to
                  protect information. These measures include encryption in transit, encryption of
                  stored OAuth credentials, access controls, and security monitoring. No
                  transmission or storage system can be guaranteed to be completely secure.
                </p>
                <p id="google-data-storage">
                  We do not copy or synchronize an entire Google Drive or email account. Relevant
                  content returned for a request may be processed temporarily and may appear in the
                  conversation history, tool-execution record, or output saved for you.
                </p>
              </section>

              <section className={styles.section} id="retention">
                <h2>How long we keep information</h2>
                <h3>Guest widget sessions</h3>
                <p>
                  When a site enables guest chat, we collect the email address you provide, your messages,
                  session activity and associated guest memory. We check the address format and mail domain
                  and reject disposable addresses, but do not verify that you own the mailbox. Provide only
                  an address you own. We use it to send your transcript through our email provider, Mailjet.
                </p>
                <p>
                  Guest sessions end after the inactivity period shown in the widget or when you choose End chat,
                  and have a maximum lifetime of 24 hours. Background processing archives the chat and attempts
                  to email the transcript before deleting the guest's active conversations, messages, memory,
                  media and credentials. Processing and retries can delay deletion; email delivery is not
                  guaranteed. Chats without a visitor message do not generate a transcript email.
                </p>
                <p>
                  A private archive, including your email, transcript and guest memory, is retained in our
                  cloud storage for 90 days by default, subject to the service's configured archive retention.
                  The emailed copy remains with the recipient and their email provider. Security and aggregate
                  usage records may remain under the separate retention rules below. The widget remembers
                  your email in its browser storage only to prefill a new chat; ended guest sessions and their
                  conversation references are cleared. You can remove the remembered email by clearing site data.
                  Google-signed-in chat history is not subject to guest-session deletion.
                </p>
                <p>
                  We retain information for as long as needed to provide the service, maintain your
                  account, meet legal obligations, resolve disputes, enforce agreements, and
                  protect the service. Retention depends on the type of information and how you use
                  InnoMight Labs.
                </p>
                <ul>
                  <li>
                    Saved conversations and outputs remain until you delete the relevant
                    conversation or account, or until they are no longer needed for the purposes
                    described in this policy.
                  </li>
                  <li>
                    Google OAuth credentials and mailbox app passwords remain until you
                    disconnect the account, delete your account, or the authorization expires or
                    is revoked.
                  </li>
                  <li>
                    Social account credentials and details remain until you disconnect the account,
                    or until the network's authorization expires or is revoked. Records of
                    published posts are kept for 180 days.
                  </li>
                  <li>
                    Security, billing, and legal records may be retained only as reasonably
                    necessary for those purposes.
                  </li>
                </ul>
              </section>

              <section className={styles.section} id="your-controls">
                <h2>How to access and control your information</h2>
                <p id="google-data-controls">
                  Depending on the feature and applicable law, you may access, correct, export, or
                  delete information through the service or by contacting us.
                </p>
                <ul>
                  <li>You can delete individual conversations and their saved content.</li>
                  <li>
                    You can disconnect a Google integration in InnoMight Labs. Disconnecting
                    deletes the stored OAuth credentials and prevents future Google API access.
                  </li>
                  <li>
                    You can also revoke access from your{' '}
                    <a
                      className={styles.link}
                      href="https://myaccount.google.com/connections"
                      target="_blank"
                      rel="noreferrer"
                    >
                      Google Account connections
                    </a>
                    .
                  </li>
                  <li>
                    An account admin can disconnect a social account on the Connectors page, on the
                    Social tab. Disconnecting deletes the stored credentials and account details,
                    and we ask the network to end the authorization where it supports that. You can
                    also remove InnoMight Labs from the apps connected in your social network's
                    settings. For Facebook, Instagram and Threads, removing the app stops all posting
                    to the accounts you connected through it straight away, and asking Meta to delete
                    your data deletes those connected accounts and their stored credentials, with a
                    confirmation code and a status page. Facebook Pages and Instagram share one
                    Facebook sign-in, so we end it only when the last account connected through it is
                    disconnected. To have
                    data we received from any social network deleted, email us at the address below.
                    Deleting your InnoMight Labs account deletes its connected social accounts.
                  </li>
                  <li>
                    You can request account deletion, which initiates deletion of associated
                    account data and stored OAuth credentials, subject to limited legal or security
                    retention obligations.
                  </li>
                </ul>
                <p>
                  Disconnecting an integration does not reverse actions already completed in the
                  connected service and does not automatically delete connected content already
                  included in a saved InnoMight Labs conversation. You can delete that conversation
                  separately.
                </p>
              </section>

              <section className={styles.section} id="international-processing">
                <h2>International processing</h2>
                <p>
                  Depending on your location and the providers used to deliver the service,
                  information may be processed in countries with data-protection laws different
                  from those where you live. We use appropriate safeguards where required by
                  applicable law.
                </p>
              </section>

              <section className={styles.section} id="children">
                <h2>Our policy toward children</h2>
                <p>
                  InnoMight Labs is not directed to children under 13, and we do not knowingly
                  collect personal information from children under 13. Additional age requirements
                  may apply in your country.
                </p>
              </section>

              <section className={styles.section} id="changes">
                <h2>Changes to this policy</h2>
                <p>
                  We may update this policy as our service or legal obligations change. We will
                  update the effective date and provide additional notice when appropriate. If a
                  change materially affects how we use Google Workspace data, we will obtain any
                  additional consent required before using that data for a new purpose.
                </p>
              </section>

              <section className={styles.section} id="contact">
                <h2>How to contact us</h2>
                <p>
                  For privacy questions, Google-data questions, or requests concerning your
                  information, email{' '}
                  <a className={styles.link} href="mailto:privacy@innomightlabs.com">
                    privacy@innomightlabs.com
                  </a>
                  .
                </p>
                <p>
                  INNOMIGHT LABS LTD, registered in England and Wales, company number 17491874.
                  Registered office: 47 Hallgarth, Consett, England, DH8 8BL. General enquiries:{' '}
                  <a className={styles.link} href="mailto:hello@innomightlabs.com">
                    hello@innomightlabs.com
                  </a>
                  .
                </p>
              </section>
            </article>
          </div>
        </div>
      </main>
      <Footer />
    </>
  );
}
