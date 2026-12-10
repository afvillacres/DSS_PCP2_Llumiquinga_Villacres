import { Transform } from 'class-transformer';

import { IsEmail, IsString, Matches, MaxLength } from 'class-validator';

export class VerifyEmailDto {
  @Transform(({ value }) =>
    typeof value === 'string' ? value.trim().toLowerCase() : value,
  )
  @IsEmail()
  @MaxLength(150)
  email!: string;

  @IsString()
  @Matches(/^[0-9]{6}$/, {
    message: 'El código debe tener 6 dígitos',
  })
  code!: string;
}
