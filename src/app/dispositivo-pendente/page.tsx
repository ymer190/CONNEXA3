import { cookies } from "next/headers";
import Link from "next/link";
import { DeviceApprovalRefresh } from "./refresh-button";

export default async function DevicePendingPage() {
  const cookieStore = await cookies();
  const deviceId = cookieStore.get("connexa-device-id")?.value ?? "";

  return (
    <main className="auth-page">
      <section className="auth-card">
        <p className="auth-eyebrow">CONNEXA · AUTORIZAÇÃO DE DISPOSITIVO</p>
        <h1>Aguardando liberação da TI</h1>
        <p className="auth-description">
          Este navegador foi registrado para sua conta. Os recursos da plataforma
          ficam indisponíveis até que um administrador da TI aprove o dispositivo.
        </p>
        {deviceId ? (
          <div className="auth-description">
            <p>Código deste dispositivo (compartilhe somente com a equipe de TI):</p>
            <code>{deviceId}</code>
          </div>
        ) : null}
        <DeviceApprovalRefresh />
        <p className="auth-description">
          Se você já tem outro dispositivo autorizado, peça a liberação por ele.
        </p>
        <Link href="/login">Voltar ao acesso</Link>
      </section>
    </main>
  );
}
