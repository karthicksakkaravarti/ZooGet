import type { Metadata } from "next";
import { Operations } from "../../components/operations";

export const metadata: Metadata = {
  title: "Hub Operations | ZooGet",
  robots: { index: false, follow: false }
};

export default function OperationsPage() {
  return <Operations />;
}
