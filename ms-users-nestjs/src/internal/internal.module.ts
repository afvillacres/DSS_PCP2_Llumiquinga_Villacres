import {
  Controller,
  DefaultValuePipe,
  Get,
  Headers,
  Injectable,
  Module,
  NotFoundException,
  Param,
  ParseIntPipe,
  ParseUUIDPipe,
  Query,
  UnauthorizedException,
} from '@nestjs/common';

import { ConfigService } from '@nestjs/config';
import { timingSafeEqual } from 'node:crypto';
import { DataSource } from 'typeorm';
import { Public } from '../auth/decorators/public/public.decorator.js';
import { Roles } from '../auth/decorators/roles/roles.decorator.js';
import { UsersService } from '../users/users.service.js';
import { UsersModule } from '../users/users.module.js';

function safeCompare(received: string, expected: string): boolean {
  const a = Buffer.from(received);
  const b = Buffer.from(expected);

  if (a.length !== b.length) {
    return false;
  }

  return timingSafeEqual(a, b);
}

/**
 * API interna service-to-service.
 *
 * No se expone a usuarios finales: exige la clave compartida
 * X-Internal-Api-Key. El microservicio de Órdenes la usa para comprobar
 * que el cliente realmente existe en la base de datos de Usuarios antes
 * de procesar un pedido.
 */
@Injectable()
@Controller('internal')
export class InternalController {
  constructor(
    private readonly usersService: UsersService,

    private readonly configService: ConfigService,
  ) {}

  @Public()
  @Get('users/:id')
  async getUser(
    @Param('id', new ParseUUIDPipe({ version: '4' })) id: string,
    @Headers('x-internal-api-key') apiKey?: string,
  ) {
    const expected = this.configService.getOrThrow<string>('INTERNAL_API_KEY');

    if (!apiKey || !safeCompare(apiKey, expected)) {
      throw new UnauthorizedException('Clave interna inválida');
    }

    const user = await this.usersService.findActiveWithRoles(id);

    if (!user) {
      throw new NotFoundException('Usuario no encontrado');
    }

    const roles =
      user.userRoles
        ?.filter((userRole) => userRole.estado && userRole.role?.estado)
        .map((userRole) => userRole.role.rol) ?? [];

    return {
      id: user.id,
      username: user.username,
      email: user.email,
      estado: user.estado,
      emailVerified: user.emailVerified,
      roles: [...new Set(roles)],
    };
  }
}

/**
 * Consulta de la bitácora append-only. Solo ADMIN.
 */
@Controller('audit')
export class AuditController {
  constructor(private readonly dataSource: DataSource) {}

  @Get()
  @Roles('ADMIN')
  async findAll(
    @Query('page', new DefaultValuePipe(1), ParseIntPipe) page: number,
    @Query('limit', new DefaultValuePipe(50), ParseIntPipe) limit: number,
  ) {
    const safePage = Math.max(page, 1);
    const safeLimit = Math.min(Math.max(limit, 1), 200);

    const data = await this.dataSource.query(
      `
        SELECT id, tabla, accion, actor_id, detalle, fecha
        FROM audit_log
        ORDER BY fecha DESC
        LIMIT $1 OFFSET $2
      `,
      [safeLimit, (safePage - 1) * safeLimit],
    );

    const [{ total }] = (await this.dataSource.query(
      'SELECT COUNT(*)::int AS total FROM audit_log',
    )) as { total: number }[];

    return {
      data,
      meta: {
        page: safePage,
        limit: safeLimit,
        total,
        totalPages: Math.ceil(total / safeLimit),
      },
    };
  }
}

@Module({
  imports: [UsersModule],
  controllers: [InternalController, AuditController],
})
export class InternalModule {}
