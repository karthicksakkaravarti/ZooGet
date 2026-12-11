import type { Metadata } from "next";
import { Operations } from "../../components/operations";

export const metadata: Metadata = {
  title: "Delivery Partner | ZooGet",
  robots: { index: false, follow: false }
};

export default function DeliveryPage() {
  return <Operations deliveryPartner />;
}
