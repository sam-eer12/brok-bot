import { pageMetadata } from "../seo";
import { Policy } from "../policy";

export function generateMetadata() {
  return pageMetadata(
    "/privacy",
    "Privacy Policy | Brok Bot",
    "How the Brok Bot website and Mac app handle information, what stays on your Mac, and what connected services receive.",
  );
}

export default function Privacy() {
  return (
    <Policy title="Privacy Policy">
      <p>This policy explains how Sameer Gupta’s Brok Bot website and native macOS app handle information. You can browse the site and download the app without creating a Brok Bot account.</p>
      <h2>Visiting this site</h2>
      <p>The site serves its fonts and screenshots locally and uses no advertising cookies or analytics scripts. The web host receives standard request details such as your IP address, browser information, requested page, and time of access. It may log these details to serve and protect the site.</p>
      <h2>GitHub and external links</h2>
      <p>The site fetches the public star count and release information from GitHub on the server. Your browser refreshes the star count through the website. GitHub also hosts the downloads and issue tracker. Requests you make to GitHub share connection information with GitHub under its <a href="https://docs.github.com/en/site-policy/privacy-policies/github-general-privacy-statement">privacy statement</a>. Other sites, including the developer’s portfolio, have their own data practices.</p>
      <h2>On your Mac</h2>
      <p>Brok Bot stores conversations, agent memory, preferences, and usage records on your Mac. It uses macOS Keychain for saved API keys and site credentials. The app does not collect usage telemetry. If automatic update checks are enabled, the app contacts the update service to check for releases.</p>
      <h2>Models, tools, and permissions</h2>
      <p>When you use a cloud model, the provider receives your prompts and relevant context. This can include excerpts from files, previous messages, and tool results. A local model can process prompts on your Mac. Browsing, remote tools, connected apps, or a cloud fallback can still send information over the network.</p>
      <p>Agents can use data from apps and folders you allow, such as Calendar, Mail, and Finder. Review access in Brok Bot’s Privacy settings and in macOS System Settings under Privacy &amp; Security. Each provider controls how it stores and uses the data it receives.</p>
      <h2>Retention and deletion</h2>
      <p>Use the app’s history and memory controls to clear browsing data and forget saved preferences. You can also disconnect services and revoke keys with the provider. Removing a local record does not delete copies held by a provider or in backups. Contact that provider about its retention and deletion options.</p>
      <h2>Questions and support</h2>
      <p>Information you post in a public GitHub issue is visible to others. If you contact the developer privately, your contact details and message are used to respond to your request. Changes to this policy will appear here with a revised date.</p>
    </Policy>
  );
}
