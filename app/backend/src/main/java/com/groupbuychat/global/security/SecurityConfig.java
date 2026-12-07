package com.groupbuychat.global.security;

import com.groupbuychat.domain.member.service.MemberService;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;
import org.springframework.context.annotation.Lazy;
import org.springframework.http.HttpMethod;
import org.springframework.http.HttpStatus;
import org.springframework.security.config.annotation.web.builders.HttpSecurity;
import org.springframework.security.config.annotation.web.configurers.AbstractHttpConfigurer;
import org.springframework.security.config.http.SessionCreationPolicy;
import org.springframework.security.crypto.bcrypt.BCryptPasswordEncoder;
import org.springframework.security.crypto.password.PasswordEncoder;
import org.springframework.security.web.SecurityFilterChain;
import org.springframework.security.web.authentication.HttpStatusEntryPoint;
import org.springframework.security.web.authentication.UsernamePasswordAuthenticationFilter;
import org.springframework.web.cors.CorsConfiguration;
import org.springframework.web.cors.CorsConfigurationSource;
import org.springframework.web.cors.UrlBasedCorsConfigurationSource;

import java.util.List;

@Configuration
public class SecurityConfig {

    @Value("${app.cors.allowed-origins}")
    private List<String> allowedOrigins;

    @Bean
    public PasswordEncoder passwordEncoder() {
        return new BCryptPasswordEncoder();
    }

    @Bean
    public SecurityFilterChain securityFilterChain(HttpSecurity http, @Lazy MemberService memberService) throws Exception {
        http
                .csrf(AbstractHttpConfigurer::disable)
                .cors(c -> c.configurationSource(corsConfigurationSource()))
                .formLogin(AbstractHttpConfigurer::disable)
                .httpBasic(AbstractHttpConfigurer::disable)
                .logout(AbstractHttpConfigurer::disable)
                .sessionManagement(s -> s.sessionCreationPolicy(SessionCreationPolicy.STATELESS))
                .exceptionHandling(e -> e.authenticationEntryPoint(new HttpStatusEntryPoint(HttpStatus.UNAUTHORIZED)))
                .addFilterBefore(new JwtAuthenticationFilter(memberService), UsernamePasswordAuthenticationFilter.class)
                .authorizeHttpRequests(auth -> auth
                        // 헬스체크·메트릭 (로드밸런서 / 모니터링용)
                        .requestMatchers("/actuator/health/**", "/actuator/prometheus", "/actuator/info").permitAll()
                        .requestMatchers("/livez", "/readyz").permitAll()  // 서비스 포트의 상태 확인 (관리 포트 분리 뒤에도 사용)
                        .requestMatchers("/error").permitAll()  // 400 등 오류 응답이 401 로 바뀌지 않도록
                        // 프론트엔드 정적 파일 (화면 이동은 #/ 해시 라우팅이라 이 경로만 필요)
                        .requestMatchers(HttpMethod.GET, "/", "/index.html", "/assets/**").permitAll()
                        .requestMatchers("/api/v1/auth/signup", "/api/v1/auth/login").permitAll()
                        .requestMatchers("/ws/**").permitAll()      // STOMP CONNECT 시점에 JWT 검증 (WebSocketConfig)
                        .requestMatchers("/files/**").permitAll()   // 업로드 이미지 조회
                        // 로그인 필요한 조회
                        .requestMatchers(HttpMethod.GET, "/api/v1/group-buying/my",
                                "/api/v1/group-buying/*/participants").authenticated()
                        .requestMatchers(HttpMethod.GET, "/api/v1/chatrooms/my",
                                "/api/v1/chatrooms/*/messages", "/api/v1/chatrooms/*/messages/recent",
                                "/api/v1/chatrooms/*/participants").authenticated()
                        // 비회원 조회 허용: 공동구매·채팅방 목록/상세
                        .requestMatchers(HttpMethod.GET, "/api/v1/group-buying", "/api/v1/group-buying/**").permitAll()
                        .requestMatchers(HttpMethod.GET, "/api/v1/chatrooms", "/api/v1/chatrooms/**").permitAll()
                        // API 문서: 로컬 개발용. 운영은 SPRINGDOC_*_ENABLED=false 로 경로 자체가 없음 (config/app/compose.yml)
                        .requestMatchers("/swagger-ui/**", "/swagger-ui.html", "/v3/api-docs/**").permitAll()
                        .anyRequest().authenticated());
        return http.build();
    }

    @Bean
    public CorsConfigurationSource corsConfigurationSource() {
        CorsConfiguration c = new CorsConfiguration();
        c.setAllowedOrigins(allowedOrigins);
        c.setAllowedMethods(List.of("GET", "POST", "PUT", "PATCH", "DELETE", "OPTIONS"));
        c.setAllowedHeaders(List.of("*"));
        c.setAllowCredentials(true);
        UrlBasedCorsConfigurationSource source = new UrlBasedCorsConfigurationSource();
        source.registerCorsConfiguration("/**", c);
        return source;
    }
}
