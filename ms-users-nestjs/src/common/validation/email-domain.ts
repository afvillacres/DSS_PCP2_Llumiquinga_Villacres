import { BadRequestException } from '@nestjs/common';
import { promises as dns } from 'node:dns';

/**
 * Dominios desechables o reservados para documentación/pruebas.
 * Se bloquean para impedir registros con correos falsos.
 */
const BLOCKED_DOMAINS = new Set([
  'example.com',
  'example.org',
  'example.net',
  'test.com',
  'test.local',
  'localhost',
  'invalid',
  'mailinator.com',
  'guerrillamail.com',
  'guerrillamail.net',
  '10minutemail.com',
  '10minutemail.net',
  'tempmail.com',
  'temp-mail.org',
  'temp-mail.io',
  'yopmail.com',
  'yopmail.fr',
  'trashmail.com',
  'sharklasers.com',
  'getnada.com',
  'dispostable.com',
  'maildrop.cc',
  'throwawaymail.com',
  'fakeinbox.com',
  'mailnesia.com',
  'spam4.me',
  'grr.la',
  'mail.tm',
]);

const MX_TIMEOUT_MS = 3_000;

function withTimeout<T>(promise: Promise<T>, ms: number): Promise<T> {
  return Promise.race([
    promise,
    new Promise<T>((_resolve, reject) => {
      setTimeout(() => reject(new Error('DNS timeout')), ms).unref();
    }),
  ]);
}

/**
 * Verifica que el correo use un dominio real y con capacidad de recibir
 * correo (registros MX). El código de verificación enviado al correo es el
 * segundo control: aunque alguien escriba un dominio válido, no podrá
 * completar el registro sin acceso al buzón.
 */
export async function assertVerifiableEmail(
  email: string,
  requireMx: boolean,
): Promise<void> {
  const domain = email.trim().toLowerCase().split('@')[1];

  if (!domain) {
    throw new BadRequestException('El correo no es válido');
  }

  if (BLOCKED_DOMAINS.has(domain)) {
    throw new BadRequestException(
      'El dominio del correo no está permitido. Use un correo real y verificable',
    );
  }

  if (!requireMx) {
    return;
  }

  try {
    const records = await withTimeout(dns.resolveMx(domain), MX_TIMEOUT_MS);

    if (!records.length) {
      throw new Error('Sin registros MX');
    }
  } catch {
    throw new BadRequestException(
      'El correo no pertenece a un dominio verificable (sin registros MX)',
    );
  }
}
