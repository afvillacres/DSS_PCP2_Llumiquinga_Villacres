import {
  Injectable,
  Logger,
  ServiceUnavailableException,
} from '@nestjs/common';

import { ConfigService } from '@nestjs/config';

export type MailPurpose = 'EMAIL_VERIFICATION' | 'LOGIN_2FA';

/**
 * Envío del código de verificación.
 *
 * Modos:
 *
 * - console: imprime el código en el log del contenedor. Útil para la
 *   sustentación cuando no se dispone de un proveedor SMTP en el equipo.
 * - api: envía un correo real usando un proveedor HTTP compatible con
 *   Resend (POST /emails con Authorization: Bearer <API_KEY>).
 *
 * En ambos modos el código se genera en el servidor y nunca se devuelve
 * en la respuesta HTTP.
 */
@Injectable()
export class MailService {
  private readonly logger = new Logger(MailService.name);

  constructor(private readonly configService: ConfigService) {}

  async sendVerificationCode(
    to: string,
    code: string,
    purpose: MailPurpose,
  ): Promise<void> {
    const mode = this.configService.get<string>('MAIL_MODE') ?? 'console';

    const subject =
      purpose === 'EMAIL_VERIFICATION'
        ? 'SecureShop - Verifica tu correo'
        : 'SecureShop - Código de segundo factor (2FA)';

    const text = [
      'SecureShop',
      '',
      purpose === 'EMAIL_VERIFICATION'
        ? 'Tu código para verificar el correo es:'
        : 'Tu código de verificación 2FA es:',
      '',
      code,
      '',
      'El código expira en pocos minutos y solo puede usarse una vez.',
      'Si no solicitaste este código, ignora este mensaje.',
    ].join('\n');

    if (mode === 'console') {
      this.logger.warn(
        `[MAIL:console] destino=${to} asunto="${subject}" codigo=${code}`,
      );
      return;
    }

    const url = this.configService.get<string>('EMAIL_API_URL');
    const apiKey = this.configService.get<string>('EMAIL_API_KEY');
    const from =
      this.configService.get<string>('MAIL_FROM') ??
      'SecureShop <no-reply@secureshop.local>';

    if (!url || !apiKey) {
      throw new ServiceUnavailableException(
        'El envío de correo no está configurado (EMAIL_API_URL / EMAIL_API_KEY)',
      );
    }

    let response: Response;

    try {
      response = await fetch(url, {
        method: 'POST',
        headers: {
          'Content-Type': 'application/json',
          Authorization: `Bearer ${apiKey}`,
        },
        body: JSON.stringify({
          from,
          to: [to],
          subject,
          text,
        }),
        signal: AbortSignal.timeout(10_000),
      });
    } catch {
      throw new ServiceUnavailableException(
        'No fue posible contactar al proveedor de correo',
      );
    }

    if (!response.ok) {
      this.logger.error(
        `Proveedor de correo respondió ${response.status} para ${to}`,
      );

      throw new ServiceUnavailableException(
        'No fue posible enviar el código de verificación',
      );
    }
  }
}
