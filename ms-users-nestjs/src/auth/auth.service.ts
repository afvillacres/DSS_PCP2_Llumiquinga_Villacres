import {
  BadRequestException,
  ForbiddenException,
  HttpException,
  HttpStatus,
  Injectable,
  NotFoundException,
  OnModuleInit,
  ServiceUnavailableException,
  UnauthorizedException,
} from '@nestjs/common';

import { ConfigService } from '@nestjs/config';
import { InjectRepository } from '@nestjs/typeorm';
import { JwtService } from '@nestjs/jwt';
import * as argon2 from 'argon2';
import { randomBytes, randomInt } from 'node:crypto';
import { IsNull, Repository } from 'typeorm';
import { UsersService } from '../users/users.service.js';
import { User } from '../users/entities/user.entity.js';
import { MailService } from '../common/mail/mail.service.js';
import { AuthChallenge } from './entities/auth-challenge.entity.js';
import { LoginDto } from './dto/login.dto/login.dto.js';
import { RegisterDto } from './dto/register.dto.js';
import { VerifyEmailDto } from './dto/verify-email.dto.js';
import { VerifyTwoFactorDto } from './dto/verify-two-factor.dto.js';
import { ResendTwoFactorDto } from './dto/resend-two-factor.dto.js';
import { GoogleLoginDto } from './dto/google-login.dto.js';
import { JwtPayload } from './interfaces/jwt-payload/jwt-payload.interface.js';

type ChallengePurpose = 'EMAIL_VERIFICATION' | 'LOGIN_2FA';

@Injectable()
export class AuthService implements OnModuleInit {
  private dummyHash = '';

  constructor(
    private readonly usersService: UsersService,

    private readonly jwtService: JwtService,

    private readonly configService: ConfigService,

    private readonly mailService: MailService,

    @InjectRepository(AuthChallenge)
    private readonly challengesRepository: Repository<AuthChallenge>,
  ) {}

  async onModuleInit(): Promise<void> {
    /*
     * Hash ficticio para reducir
     * diferencias temporales entre:
     *
     * usuario inexistente
     * contraseña incorrecta.
     */
    this.dummyHash = await argon2.hash(randomBytes(32).toString('hex'), {
      type: argon2.argon2id,
    });
  }

  /**
   * Registro público con correo verificable.
   * El usuario queda sin poder iniciar sesión hasta verificar el correo.
   */
  async register(dto: RegisterDto) {
    const user = await this.usersService.registerSelf(dto);
    const challenge = await this.issueChallenge(user, 'EMAIL_VERIFICATION');

    return {
      message:
        'Registro exitoso. Revisa tu correo e ingresa el código de verificación',
      email: user.email,
      requiresEmailVerification: true,
      challengeId: challenge.id,
      expiresAt: challenge.expiresAt,
    };
  }

  /**
   * Paso 1 del inicio de sesión:
   * valida contraseña y envía el código 2FA. NO entrega JWT todavía.
   */
  async login(dto: LoginDto) {
    const user = await this.usersService.findForAuthentication(dto.identifier);

    /*
     * Aunque no exista el usuario,
     * ejecutamos argon2.verify()
     * contra un hash ficticio.
     */
    const hash = user?.passwordHash ?? this.dummyHash;

    const validPassword = await argon2.verify(hash, dto.password);

    if (!user || !validPassword) {
      throw new UnauthorizedException('Credenciales inválidas');
    }

    if (!user.emailVerified) {
      throw new ForbiddenException(
        'El correo aún no ha sido verificado. Complete la verificación para iniciar sesión',
      );
    }

    const challenge = await this.issueChallenge(user, 'LOGIN_2FA');

    return {
      requires2fa: true,
      challengeId: challenge.id,
      expiresAt: challenge.expiresAt,
      emailHint: this.maskEmail(user.email),
      message: 'Se envió un código de verificación al correo registrado',
    };
  }

  async verifyEmail(dto: VerifyEmailDto) {
    const user = await this.usersService.findByEmail(dto.email);

    if (!user) {
      throw new BadRequestException('Código de verificación inválido');
    }

    const challenge = await this.findActiveChallenge(
      user.id,
      'EMAIL_VERIFICATION',
    );

    await this.consumeCode(challenge, dto.code);
    await this.usersService.markEmailVerified(user.id);

    return {
      verified: true,
      message: 'Correo verificado correctamente. Ya puede iniciar sesión',
    };
  }

  /**
   * Paso 2 del inicio de sesión: valida el código 2FA y recién emite el JWT.
   */
  async verifyTwoFactor(dto: VerifyTwoFactorDto) {
    const challenge = await this.findChallengeById(dto.challengeId);

    if (!challenge || challenge.purpose !== 'LOGIN_2FA') {
      throw new UnauthorizedException('Desafío 2FA inválido o expirado');
    }

    await this.consumeCode(challenge, dto.code);

    const user = await this.usersService.findActiveWithRoles(challenge.userId);

    if (!user) {
      throw new UnauthorizedException('Usuario no autorizado');
    }

    return this.issueAccessToken(user);
  }

  /**
   * Reenvía un código manteniendo el mismo propósito. No revela si el
   * desafío existe: responde igual en todos los casos.
   */
  async resend(dto: ResendTwoFactorDto) {
    const challenge = await this.findChallengeById(dto.challengeId);

    if (!challenge || challenge.consumedAt) {
      return {
        message: 'Si el desafío es válido, se envió un nuevo código',
      };
    }

    const user = await this.usersService.findActiveWithRoles(challenge.userId);

    if (!user) {
      return {
        message: 'Si el desafío es válido, se envió un nuevo código',
      };
    }

    const newChallenge = await this.issueChallenge(user, challenge.purpose);

    return {
      challengeId: newChallenge.id,
      expiresAt: newChallenge.expiresAt,
      message: 'Se envió un nuevo código',
    };
  }

  /**
   * Inicio de sesión federado opcional con Google.
   * Google demuestra el correo, pero SecureShop sigue exigiendo el código
   * enviado al buzón (2FA). Requiere GOOGLE_CLIENT_ID.
   */
  async googleLogin(dto: GoogleLoginDto) {
    const clientId = this.configService.get<string>('GOOGLE_CLIENT_ID');

    if (!clientId) {
      throw new ServiceUnavailableException(
        'El inicio de sesión con Google no está configurado',
      );
    }

    let payload: {
      aud?: string;
      iss?: string;
      email?: string;
      email_verified?: string | boolean;
    };

    try {
      const response = await fetch(
        `https://oauth2.googleapis.com/tokeninfo?id_token=${encodeURIComponent(
          dto.idToken,
        )}`,
        { signal: AbortSignal.timeout(5_000) },
      );

      if (!response.ok) {
        throw new UnauthorizedException('Token de Google inválido');
      }

      payload = (await response.json()) as typeof payload;
    } catch (error) {
      if (error instanceof UnauthorizedException) {
        throw error;
      }

      throw new ServiceUnavailableException(
        'No fue posible validar el token con Google',
      );
    }

    const issuerValid =
      payload.iss === 'accounts.google.com' ||
      payload.iss === 'https://accounts.google.com';
    const emailVerified =
      payload.email_verified === true || payload.email_verified === 'true';

    if (!issuerValid || payload.aud !== clientId || !emailVerified || !payload.email) {
      throw new UnauthorizedException('Token de Google inválido');
    }

    const user = await this.usersService.findByEmail(payload.email);

    if (!user) {
      throw new NotFoundException(
        'Debe registrarse en SecureShop antes de usar Google',
      );
    }

    if (!user.emailVerified) {
      await this.usersService.markEmailVerified(user.id);
    }

    const freshUser = await this.usersService.findActiveWithRoles(user.id);

    if (!freshUser) {
      throw new UnauthorizedException('Usuario no autorizado');
    }

    const challenge = await this.issueChallenge(freshUser, 'LOGIN_2FA');

    return {
      requires2fa: true,
      challengeId: challenge.id,
      expiresAt: challenge.expiresAt,
      emailHint: this.maskEmail(freshUser.email),
      message: 'Se envió un código de verificación al correo registrado',
    };
  }

  async logout(userId: string): Promise<void> {
    await this.usersService.incrementTokenVersion(userId);
  }

  // ============================================================
  // Helpers internos
  // ============================================================

  private maskEmail(email: string): string {
    const [name, domain] = email.split('@');

    if (!name || !domain) {
      return '***';
    }

    return `${name.slice(0, 1)}***@${domain}`;
  }

  private async issueAccessToken(user: User) {
    /*
     * El JWT solamente identifica
     * al usuario.
     *
     * NO almacena roles.
     */
    const payload: JwtPayload = {
      sub: user.id,
      username: user.username,
      tokenVersion: user.tokenVersion,
      typ: 'access',
    };

    const accessToken = await this.jwtService.signAsync(payload);

    /*
     * Los roles que retornamos al cliente
     * salen de PostgreSQL.
     */
    const currentUser = await this.usersService.findActiveWithRoles(user.id);

    const roles =
      currentUser?.userRoles

        ?.filter((userRole) => userRole.estado && userRole.role?.estado)

        .map((userRole) => userRole.role.rol) ?? [];

    return {
      accessToken,

      tokenType: 'Bearer',

      expiresIn:
        this.configService.get<number>('JWT_EXPIRES_IN_SECONDS') ?? 900,

      user: {
        id: user.id,

        username: user.username,

        email: user.email,

        roles: [...new Set(roles)],
      },
    };
  }

  private async findChallengeById(
    challengeId: string,
  ): Promise<AuthChallenge | null> {
    return this.challengesRepository
      .createQueryBuilder('challenge')
      .addSelect('challenge.codeHash')
      .where('challenge.id = :challengeId', { challengeId })
      .getOne();
  }

  private async findActiveChallenge(
    userId: string,
    purpose: ChallengePurpose,
  ): Promise<AuthChallenge> {
    const challenge = await this.challengesRepository
      .createQueryBuilder('challenge')
      .addSelect('challenge.codeHash')
      .where('challenge.userId = :userId', { userId })
      .andWhere('challenge.purpose = :purpose', { purpose })
      .andWhere('challenge.consumedAt IS NULL')
      .orderBy('challenge.fechaCreacion', 'DESC')
      .getOne();

    if (!challenge || challenge.expiresAt.getTime() <= Date.now()) {
      throw new BadRequestException('Código inválido o expirado');
    }

    if (challenge.attempts >= challenge.maxAttempts) {
      throw new HttpException(
        'Demasiados intentos. Solicite un nuevo código',
        HttpStatus.TOO_MANY_REQUESTS,
      );
    }

    return challenge;
  }

  private async consumeCode(
    challenge: AuthChallenge,
    code: string,
  ): Promise<void> {
    if (challenge.consumedAt) {
      throw new UnauthorizedException('El código ya fue utilizado');
    }

    if (challenge.expiresAt.getTime() <= Date.now()) {
      throw new UnauthorizedException('El código expiró');
    }

    const attempts = Math.min(
      challenge.attempts + 1,
      challenge.maxAttempts,
    );

    let valid = false;

    try {
      valid = await argon2.verify(challenge.codeHash, code);
    } catch {
      valid = false;
    }

    if (!valid) {
      const exhausted = attempts >= challenge.maxAttempts;

      await this.challengesRepository.update(challenge.id, {
        attempts,
        consumedAt: exhausted ? new Date() : challenge.consumedAt,
      });

      if (exhausted) {
        throw new HttpException(
          'Demasiados intentos. Solicite un nuevo código',
          HttpStatus.TOO_MANY_REQUESTS,
        );
      }

      throw new BadRequestException(
        `Código inválido. Intentos restantes: ${
          challenge.maxAttempts - attempts
        }`,
      );
    }

    await this.challengesRepository.update(challenge.id, {
      attempts,
      consumedAt: new Date(),
    });
  }

  private async issueChallenge(
    user: Pick<User, 'id' | 'email'>,
    purpose: ChallengePurpose,
  ): Promise<AuthChallenge> {
    /*
     * Un nuevo código invalida los desafíos pendientes del mismo tipo.
     */
    await this.challengesRepository
      .createQueryBuilder()
      .update(AuthChallenge)
      .set({ consumedAt: new Date() })
      .where('user_id = :userId', { userId: user.id })
      .andWhere('purpose = :purpose', { purpose })
      .andWhere('consumed_at IS NULL')
      .execute();

    const code = randomInt(0, 1_000_000).toString().padStart(6, '0');

    const ttlSeconds =
      this.configService.get<number>('TWO_FACTOR_CODE_TTL_SECONDS') ?? 300;

    const maxAttempts =
      this.configService.get<number>('TWO_FACTOR_MAX_ATTEMPTS') ?? 5;

    const challenge = this.challengesRepository.create({
      userId: user.id,
      purpose,
      codeHash: await argon2.hash(code, { type: argon2.argon2id }),
      maxAttempts,
      attempts: 0,
      expiresAt: new Date(Date.now() + ttlSeconds * 1000),
      consumedAt: null,
    });

    const saved = await this.challengesRepository.save(challenge);

    await this.mailService.sendVerificationCode(user.email, code, purpose);

    return saved;
  }
}
