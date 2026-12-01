package com.groupbuychat.domain.member.dto;

import jakarta.validation.constraints.Email;
import jakarta.validation.constraints.NotBlank;
import jakarta.validation.constraints.Size;

public class AuthDtos {
    public record SignupRequest(
            @NotBlank @Email String email,
            @NotBlank @Size(min = 8, max = 64) String password,
            @NotBlank @Size(min = 2, max = 20) String nickname) {}

    public record LoginRequest(@NotBlank String email, @NotBlank String password) {}

    public record LoginResponse(Long id, String email, String nickname, String accessToken) {}

    public record MemberResponse(Long id, String email, String nickname) {}
}
