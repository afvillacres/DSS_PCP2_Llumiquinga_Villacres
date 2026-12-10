import type { Relation } from 'typeorm';

import {
  Check,
  Column,
  CreateDateColumn,
  Entity,
  Index,
  JoinColumn,
  ManyToOne,
  PrimaryGeneratedColumn,
} from 'typeorm';

import { User } from '../../users/entities/user.entity.js';

/**
 * Desafío de un solo uso para:
 *
 * - EMAIL_VERIFICATION: verificar que el correo existe y pertenece al usuario.
 * - LOGIN_2FA: segundo factor obligatorio en cada inicio de sesión.
 *
 * El código nunca se almacena en texto plano: se guarda un hash argon2id.
 */
@Entity({
  name: 'auth_challenges',
})
@Index('IDX_auth_challenges_user', ['userId'])
@Index('IDX_auth_challenges_lookup', ['userId', 'purpose', 'consumedAt'])
@Check('CHK_auth_challenges_purpose', `"purpose" IN ('EMAIL_VERIFICATION', 'LOGIN_2FA')`)
@Check('CHK_auth_challenges_attempts', `"attempts" >= 0 AND "attempts" <= "max_attempts"`)
export class AuthChallenge {
  @PrimaryGeneratedColumn('uuid')
  id!: string;

  @Column({
    name: 'user_id',
    type: 'uuid',
  })
  userId!: string;

  @ManyToOne(() => User, {
    nullable: false,
    onDelete: 'CASCADE',
  })
  @JoinColumn({
    name: 'user_id',
  })
  user!: Relation<User>;

  @Column({
    type: 'varchar',
    length: 32,
  })
  purpose!: 'EMAIL_VERIFICATION' | 'LOGIN_2FA';

  @Column({
    name: 'code_hash',
    type: 'varchar',
    length: 255,
    select: false,
  })
  codeHash!: string;

  @Column({
    type: 'integer',
    default: 0,
  })
  attempts!: number;

  @Column({
    name: 'max_attempts',
    type: 'integer',
    default: 5,
  })
  maxAttempts!: number;

  @Column({
    name: 'expires_at',
    type: 'timestamptz',
  })
  expiresAt!: Date;

  @Column({
    name: 'consumed_at',
    type: 'timestamptz',
    nullable: true,
  })
  consumedAt!: Date | null;

  @CreateDateColumn({
    name: 'fecha_creacion',
    type: 'timestamptz',
  })
  fechaCreacion!: Date;
}
