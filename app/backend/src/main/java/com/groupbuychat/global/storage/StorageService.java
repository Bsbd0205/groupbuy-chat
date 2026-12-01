package com.groupbuychat.global.storage;

import lombok.RequiredArgsConstructor;
import lombok.extern.slf4j.Slf4j;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;
import org.springframework.web.multipart.MultipartFile;

import java.io.IOException;
import java.io.UncheckedIOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.List;
import java.util.Locale;
import java.util.Set;
import java.util.UUID;

/**
 * 이미지 업로드 저장소.
 * 원본 팀 프로젝트는 AWS S3 를 사용했지만, 이 과제에서는 외부 클라우드 키 없이 동작하도록
 * 디렉터리(STORAGE_DIR)에 저장합니다. 다중 인스턴스 환경에서는 이 디렉터리를 공유 스토리지(NFS 등)로
 * 마운트해야 하며, 이는 인프라 설계에서 다룹니다.
 */
@Slf4j
@Service
@RequiredArgsConstructor
public class StorageService {
    private static final Set<String> ALLOWED_EXT = Set.of("jpg", "jpeg", "png", "gif", "webp");

    private final FileEntityRepository fileEntityRepository;

    @Value("${app.storage.dir}")
    private String storageDir;

    @Transactional
    public List<FileEntity> multiUpload(List<MultipartFile> files, String dirName) {
        return files.stream().map(f -> upload(f, dirName)).toList();
    }

    @Transactional
    public FileEntity upload(MultipartFile file, String dirName) {
        String original = file.getOriginalFilename() == null ? "file" : file.getOriginalFilename();
        String ext = original.contains(".")
                ? original.substring(original.lastIndexOf('.') + 1).toLowerCase(Locale.ROOT) : "";
        if (!ALLOWED_EXT.contains(ext)) {
            throw new IllegalArgumentException("이미지 파일(jpg, png, gif, webp)만 업로드할 수 있습니다.");
        }
        String stored = UUID.randomUUID() + "." + ext;
        try {
            Path dir = Path.of(storageDir, dirName).toAbsolutePath().normalize();
            Files.createDirectories(dir);
            file.transferTo(dir.resolve(stored));
        } catch (IOException e) {
            throw new UncheckedIOException("파일 저장 실패", e);
        }
        log.info("파일 저장: {}/{}", dirName, stored);
        return fileEntityRepository.save(FileEntity.builder()
                .fileName(original)
                .imgUrl("/files/" + dirName + "/" + stored)
                .build());
    }
}
