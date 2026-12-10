import { Transform } from 'class-transformer';

import {
  IsDateString,
  IsEmail,
  IsString,
  Matches,
  MaxLength,
  MinLength,
} from 'class-validator';

/**
 * Registro público de clientes.
 *
 * El rol NO se recibe del cliente: el servidor siempre asigna CLIENTE.
 * Así se evita que un atacante se auto-asigne ADMIN u OPERADOR.
 */
export class RegisterDto {
  @IsString()
  @Matches(/^[0-9]{10}$/, {
    message: 'La cédula debe contener exactamente 10 dígitos',
  })
  cedula!: string;

  @Transform(({ value }) => (typeof value === 'string' ? value.trim() : value))
  @IsString()
  @MinLength(2)
  @MaxLength(100)
  nombres!: string;

  @Transform(({ value }) => (typeof value === 'string' ? value.trim() : value))
  @IsString()
  @MinLength(2)
  @MaxLength(100)
  apellidos!: string;

  @IsDateString()
  fechaNacimiento!: string;

  @Transform(({ value }) =>
    typeof value === 'string' ? value.trim().toLowerCase() : value,
  )
  @IsEmail()
  @MaxLength(150)
  email!: string;

  @IsString()
  @Matches(/^[0-9]{10}$/, {
    message: 'El teléfono debe contener exactamente 10 dígitos',
  })
  telefono!: string;

  @IsString()
  @MinLength(12, {
    message: 'La contraseña debe tener al menos 12 caracteres',
  })
  @MaxLength(128)
  @Matches(/[a-z]/, { message: 'La contraseña debe incluir minúsculas' })
  @Matches(/[A-Z]/, { message: 'La contraseña debe incluir mayúsculas' })
  @Matches(/[0-9]/, { message: 'La contraseña debe incluir números' })
  @Matches(/[^A-Za-z0-9]/, {
    message: 'La contraseña debe incluir un símbolo',
  })
  password!: string;
}
