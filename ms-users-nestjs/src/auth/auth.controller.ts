import {
  Body,
  Controller,
  Get,
  HttpCode,
  HttpStatus,
  Post,
} from '@nestjs/common';

import { Throttle } from '@nestjs/throttler';
import { AuthService } from './auth.service.js';
import { Public } from './decorators/public/public.decorator.js';
import { LoginDto } from './dto/login.dto/login.dto.js';
import { RegisterDto } from './dto/register.dto.js';
import { VerifyEmailDto } from './dto/verify-email.dto.js';
import { VerifyTwoFactorDto } from './dto/verify-two-factor.dto.js';
import { ResendTwoFactorDto } from './dto/resend-two-factor.dto.js';
import { GoogleLoginDto } from './dto/google-login.dto.js';
import { CurrentUser } from './decorators/current-user/current-user.decorator.js';
import type { AuthenticatedUser } from './interfaces/authenticated-user/authenticated-user.interface.js';

@Controller('auth')
export class AuthController {
  constructor(private readonly authService: AuthService) {}

  /*
   * Registro público: SIEMPRE crea un CLIENTE.
   * El correo debe ser real y verificable.
   */
  @Public()
  @Post('register')
  @Throttle({
    default: {
      limit: 5,
      ttl: 60_000,
    },
  })
  register(
    @Body()
    dto: RegisterDto,
  ) {
    return this.authService.register(dto);
  }

  @Public()
  @Post('verify-email')
  @HttpCode(HttpStatus.OK)
  @Throttle({
    default: {
      limit: 10,
      ttl: 60_000,
    },
  })
  verifyEmail(
    @Body()
    dto: VerifyEmailDto,
  ) {
    return this.authService.verifyEmail(dto);
  }

  /*
   * Paso 1: contraseña -> envía código 2FA.
   */
  @Public()
  @Post('login')
  @HttpCode(HttpStatus.ACCEPTED)
  @Throttle({
    default: {
      limit: 5,
      ttl: 60_000,
    },
  })
  login(
    @Body()
    dto: LoginDto,
  ) {
    return this.authService.login(dto);
  }

  /*
   * Paso 2: código 2FA -> emite JWT.
   */
  @Public()
  @Post('2fa/verify')
  @HttpCode(HttpStatus.OK)
  @Throttle({
    default: {
      limit: 10,
      ttl: 60_000,
    },
  })
  verifyTwoFactor(
    @Body()
    dto: VerifyTwoFactorDto,
  ) {
    return this.authService.verifyTwoFactor(dto);
  }

  @Public()
  @Post('2fa/resend')
  @HttpCode(HttpStatus.OK)
  @Throttle({
    default: {
      limit: 3,
      ttl: 60_000,
    },
  })
  resendTwoFactor(
    @Body()
    dto: ResendTwoFactorDto,
  ) {
    return this.authService.resend(dto);
  }

  /*
   * Inicio de sesión federado opcional.
   */
  @Public()
  @Post('google')
  @HttpCode(HttpStatus.ACCEPTED)
  @Throttle({
    default: {
      limit: 5,
      ttl: 60_000,
    },
  })
  google(
    @Body()
    dto: GoogleLoginDto,
  ) {
    return this.authService.googleLogin(dto);
  }

  /*
   * Requiere JWT.
   *
   * No requiere rol particular.
   */
  @Get('me')
  me(
    @CurrentUser()
    user: AuthenticatedUser,
  ) {
    return user;
  }

  @Post('logout')
  @HttpCode(HttpStatus.NO_CONTENT)
  async logout(
    @CurrentUser()
    user: AuthenticatedUser,
  ): Promise<void> {
    await this.authService.logout(user.userId);
  }
}
