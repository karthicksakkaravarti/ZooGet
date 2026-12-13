import type { Metadata } from "next";
import { AccountDeletion } from "../../../components/account-deletion";

export const metadata: Metadata = {
  title: "Delete account | ZooGet",
  robots: { index: false, follow: false }
};

export default function AccountDeletionPage() {
  return <AccountDeletion />;
}
