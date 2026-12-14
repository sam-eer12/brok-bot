import { pageMetadata } from "../seo";
import { repo } from "../links";
import { Policy } from "../policy";

export function generateMetadata() {
  return pageMetadata(
    "/terms",
    "Terms & Conditions | Brok Bot",
    "Terms for using this site, the Brok Bot software license, and your responsibilities when running agents.",
  );
}

export default function Terms() {
  return (
    <Policy title="Terms & Conditions">
      <p>These terms cover your use of the Brok Bot website. The software has its own open-source license. These terms do not limit the rights that license grants you.</p>
      <h2>Software license</h2>
      <p>You can use, modify, and redistribute Brok Bot under the <a href={`${repo}/blob/main/LICENSE`}>Apache License 2.0</a>. If you distribute a modified copy, include the license, identify changed files, and preserve applicable notices. See the project’s <a href={`${repo}/blob/main/NOTICE`}>NOTICE</a> and <a href={`${repo}/blob/main/docs/THIRD_PARTY_NOTICES.md`}>third-party notices</a> for details.</p>
      <h2>Using the site</h2>
      <p>Use the website lawfully. Do not disrupt it, attempt to access systems without permission, or use it to distribute harmful material. The examples in the product tour illustrate possible workflows. Actual results depend on your models, settings, and permissions.</p>
      <h2>Running agents</h2>
      <p>Give agents access only to files, accounts, and services you have permission to use. Agents can make mistakes, change files, send messages, and run commands. Review important outputs, keep backups, and require approval for actions you want to check first.</p>
      <h2>External services and fees</h2>
      <p>Brok Bot charges no platform fee. Your model providers and connected services may charge you for usage, including tasks that run on a schedule. Their own terms and privacy policies apply. You control which services you connect and which credentials you supply.</p>
      <h2>Availability and warranties</h2>
      <p>The website is provided as available. We cannot guarantee uninterrupted access or that every example will remain current. The software’s warranty disclaimer and limits of liability appear in sections 7 and 8 of its license. Nothing here excludes rights that applicable law protects.</p>
      <h2>Privacy and changes</h2>
      <p>Read the <a href="/privacy">Privacy Policy</a> for details on data handling. Updates to these terms will appear on this page with a revised date.</p>
    </Policy>
  );
}
