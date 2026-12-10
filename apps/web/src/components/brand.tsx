import Image from "next/image";

export function Brand() {
  return <a className="brand" href="/">
    <Image className="brand-mark" src="/brand/zooget-mark.png" alt="" width={30} height={38} loading="eager" />
    <Image className="brand-wordmark" src="/brand/zooget-wordmark.png" alt="ZooGet" width={108} height={25} loading="eager" />
  </a>;
}
