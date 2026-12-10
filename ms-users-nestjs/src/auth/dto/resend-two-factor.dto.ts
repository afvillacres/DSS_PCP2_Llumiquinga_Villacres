import { IsUUID } from 'class-validator';

export class ResendTwoFactorDto {
  @IsUUID('4')
  challengeId!: string;
}
