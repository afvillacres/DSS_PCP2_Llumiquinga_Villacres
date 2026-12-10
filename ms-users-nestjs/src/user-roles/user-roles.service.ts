import {
  ConflictException,
  ForbiddenException,
  Injectable,
  NotFoundException,
} from '@nestjs/common';

import { DataSource, QueryFailedError } from 'typeorm';

import { UsersService } from '../users/users.service.js';

import { User } from '../users/entities/user.entity.js';

import { Role } from '../roles/entities/role.entity.js';

import { CreateUserRoleDto } from './dto/create-user-role.dto.js';

import { UserRole } from './entities/user-role.entity.js';

@Injectable()
export class UserRolesService {
  constructor(
    private readonly dataSource: DataSource,

    private readonly usersService: UsersService,
  ) {}

  /**
   * Reglas de negocio anti-escalada:
   *
   * 1. Un administrador NO puede modificar sus propios roles.
   * 2. Un ADMIN no puede adquirir CLIENTE/OPERADOR (evita autocomprarse
   *    o autoaprobarse pedidos).
   * 3. Un CLIENTE/OPERADOR no puede ser promovido a ADMIN (evita que una
   *    cuenta de compra se convierta en administrador).
   *
   * La misma regla #2 está replicada en un trigger de PostgreSQL
   * (defensa en profundidad).
   */
  async create(dto: CreateUserRoleDto, actorId: string) {
    if (actorId === dto.userId) {
      throw new ForbiddenException(
        'Un administrador no puede modificar sus propios roles',
      );
    }

    return this.dataSource.transaction(async (manager) => {
      await manager.query(`SELECT set_config('app.actor_id', $1, true)`, [
        actorId,
      ]);

      const user = await manager.findOne(User, {
        where: { id: dto.userId },
      });

      if (!user) {
        throw new NotFoundException('Usuario no encontrado');
      }

      const role = await manager.findOne(Role, {
        where: { id: dto.roleId, estado: true },
      });

      if (!role) {
        throw new NotFoundException('Rol no encontrado');
      }

      const currentRelations = await manager.find(UserRole, {
        where: { userId: dto.userId },
        relations: { role: true },
      });

      const currentRoles = new Set(
        currentRelations
          .filter((relation) => relation.estado && relation.role?.estado)
          .map((relation) => relation.role.rol.toUpperCase()),
      );

      const newRole = role.rol.toUpperCase();

      if (
        newRole === 'ADMIN' &&
        (currentRoles.has('CLIENTE') || currentRoles.has('OPERADOR'))
      ) {
        throw new ForbiddenException(
          'Un usuario con roles de compra u operación no puede ser promovido a ADMIN',
        );
      }

      if (
        (newRole === 'CLIENTE' || newRole === 'OPERADOR') &&
        currentRoles.has('ADMIN')
      ) {
        throw new ForbiddenException(
          'Un administrador no puede adquirir roles de compra u operación',
        );
      }

      if (currentRoles.has(newRole)) {
        throw new ConflictException('El usuario ya posee este rol');
      }

      const relation = manager.create(UserRole, {
        userId: dto.userId,
        roleId: dto.roleId,
        estado: true,
      });

      try {
        return await manager.save(relation);
      } catch (error) {
        if (
          error instanceof QueryFailedError &&
          (error.driverError as { code?: string })?.code === '23505'
        ) {
          throw new ConflictException('El usuario ya posee este rol');
        }

        throw error;
      }
    });
  }

  async findByUser(userId: string) {
    const exists = await this.usersService.exists(userId);

    if (!exists) {
      throw new NotFoundException('Usuario no encontrado');
    }

    return this.dataSource.getRepository(UserRole).find({
      where: {
        userId,
      },

      relations: {
        role: true,
      },

      order: {
        fechaAsignacion: 'DESC',
      },
    });
  }

  async remove(userId: string, roleId: string, actorId: string): Promise<void> {
    if (actorId === userId) {
      throw new ForbiddenException(
        'Un administrador no puede modificar sus propios roles',
      );
    }

    await this.dataSource.transaction(async (manager) => {
      await manager.query(`SELECT set_config('app.actor_id', $1, true)`, [
        actorId,
      ]);

      const role = await manager.findOne(Role, { where: { id: roleId } });

      if (role?.rol.toUpperCase() === 'ADMIN') {
        const activeAdmins = await manager
          .createQueryBuilder(UserRole, 'userRole')
          .innerJoin('userRole.role', 'role')
          .innerJoin('userRole.user', 'user')
          .where('UPPER(role.rol) = :admin', { admin: 'ADMIN' })
          .andWhere('userRole.estado = TRUE')
          .andWhere('role.estado = TRUE')
          .andWhere('user.estado = TRUE')
          .andWhere('user.fechaEliminacion IS NULL')
          .getCount();

        if (activeAdmins <= 1) {
          throw new ForbiddenException(
            'No se puede retirar el rol ADMIN al último administrador activo',
          );
        }
      }

      const result = await manager.delete(UserRole, { userId, roleId });

      if (!result.affected) {
        throw new NotFoundException('La asignación usuario-rol no existe');
      }
    });
  }
}
