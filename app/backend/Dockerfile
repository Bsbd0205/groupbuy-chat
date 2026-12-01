# 1단계: 빌드
FROM gradle:8.14-jdk21 AS builder
WORKDIR /app
COPY build.gradle settings.gradle ./
RUN gradle dependencies --no-daemon -q > /dev/null 2>&1 || true
COPY src src
RUN gradle bootJar --no-daemon -q

# 2단계: 실행 (JRE 만 포함, root 가 아닌 사용자로 실행)
FROM eclipse-temurin:21-jre
WORKDIR /app
RUN groupadd --system app && useradd --system --gid app app \
    && mkdir -p /app/uploads && chown -R app:app /app
COPY --from=builder /app/build/libs/*.jar app.jar
USER app
EXPOSE 8080
# 헬스체크는 로드밸런서/모니터링에서 /actuator/health/readiness 로 수행
ENTRYPOINT ["java", "-XX:MaxRAMPercentage=75", "-jar", "app.jar"]
