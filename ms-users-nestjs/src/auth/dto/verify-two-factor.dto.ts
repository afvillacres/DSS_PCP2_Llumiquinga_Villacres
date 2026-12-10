import { IsString, IsUUID, Matches } from 'class-validator';

export class VerifyTwoFactorDto {
  @IsUUID('4')
  challengeId!: string;

  @IsString()
  @Matches(/^[0-9]{6}$/, {
    message: 'El código debe tener 6 dígitos',
  })
  code!: string;
}
