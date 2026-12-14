import type { Metadata } from "next";
import { AccountDeletion } from "../../../components/account-deletion";
import { PilotAccountDeletion } from "../../../components/pilot-account-deletion";
import { pilotDeletionConfig } from "../../../components/pilot-account-deletion-model";

export const metadata: Metadata = {
  title: "Delete account | ZooGet",
  robots: { index: false, follow: false }
};

export default function AccountDeletionPage() {
  return pilotDeletionConfig ? <PilotAccountDeletion config={pilotDeletionConfig} /> : <AccountDeletion />;
}
