import multer from 'multer';
import { AppError } from '../utils/errors.js';
import { maxFileBytes } from '../verification/fileType.js';

const atOnce = 2;

// Files are kept in memory while they are checked, so only a few are accepted at a time
export function createUpload() {
  let active = 0;
  const receive = multer({
    storage: multer.memoryStorage(),
    limits: { fileSize: maxFileBytes, files: 1, fields: 5, fieldSize: 1000, parts: 7 },
  }).single('file');

  return (req, res, next) => {
    if (active >= atOnce) {
      res.set('Retry-After', '5');
      next(new AppError(503, 'server_busy', 'The server is busy. The upload will be repeated.'));
      return;
    }
    active += 1;
    let released = false;
    const release = () => {
      if (released) return;
      released = true;
      active -= 1;
    };
    // The memory is in use until the request is answered, not only until it is received
    res.once('close', release);
    receive(req, res, (error) => {
      if (!error) return next();
      if (error.code === 'LIMIT_FILE_SIZE') {
        return next(new AppError(413, 'file_too_large', 'Files can be up to 10 MB.'));
      }
      if (error instanceof multer.MulterError || /multipart|boundary|form/i.test(error.message)) {
        return next(new AppError(400, 'invalid_upload', 'The upload could not be read.'));
      }
      return next(error);
    });
  };
}
